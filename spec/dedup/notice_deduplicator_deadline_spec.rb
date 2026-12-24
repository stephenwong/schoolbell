# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../support/notice_deduplicator_context"
require_relative "../../lib/security/log_redactor"
require_relative "../../lib/store/firestore_repo"
require_relative "../../lib/dedup/notice_deduplicator"

RSpec.describe SchoolBell::Dedup::NoticeDeduplicator do
  include_context "notice deduplicator"

  describe "#run deadline handling (#13)" do
    it "skips the Decisions apply phase when decide advances the clock past the deadline (#13)" do
      seed_notice("a", title: "Athletics Carnival", status: "approved")
      seed_notice("b", title: "Track Exhibition Gala")
      clock, base, advance_clock = mutable_clock
      deduper = build_deduper(clock: clock)
      allow(logger).to receive(:warn)
      stub_decisions_pick(decisions_client, prefix: "n",
                                            confidence: 0.95) do |deadline: nil, **|
        expect(deadline).to eq(base + 50)
        advance_clock.call(base + 60)
      end

      result = deduper.run(deadline: base + 50)

      expect(decisions_client).to have_received(:decide)
      expect(result).to eq(expected_counts(incomplete: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(logger).to have_received(:warn).with(hash_including(event: "dedup_sweep_deadline_exceeded"))
    end

    it "still merges when the button allows 50 seconds, measured by its own clock" do
      seed_notice("a", title: "Athletics Carnival", status: "approved")
      seed_notice("b", title: "Athletics Carnival")

      result = build_deduper.run(deadline: Process.clock_gettime(Process::CLOCK_MONOTONIC) + 50)

      expect(result).to eq(expected_counts(merged: 1))
    end

    it "never starts fallback writes after the deadline has expired (#13)" do
      seed_notice("c", title: "Sport Uniform Day", start_date: "2026-12-21", year_groups: ["Year 2"])
      upsert_sport_routine("r")
      clock, base, advance_clock = mutable_clock
      deduper = build_deduper(clock: clock)
      allow(decisions_client).to receive(:decide) do |**|
        advance_clock.call(base + 60)
        raise SchoolBell::Extraction::DecisionError, "timeout"
      end

      result = deduper.run(deadline: base + 50)

      expect(decisions_client).to have_received(:decide)
      expect(result).to eq(expected_counts(incomplete: 1))
      expect(repo.get_notice(fp("c"))[:status]).to eq("pending")
    end
  end

  describe "deadline expiry between sweep phases (#13)" do
    # Returns a clock that stays before the deadline for the first
    # `threshold` calls and jumps past it afterwards.
    def counting_clock(threshold)
      base = 1_000.0
      calls = 0
      clock = lambda do
        calls += 1
        calls > threshold ? base + 60 : base
      end
      [clock, base]
    end

    before do
      seed_notice("a", title: "Athletics Carnival", status: "approved")
      seed_notice("b", title: "Track Exhibition Gala")
    end

    it "returns partial counts when the deadline expires right after the canonical phase" do
      seed_notice("c", title: "Athletics Carnival")
      clock, base = counting_clock(3)
      allow(logger).to receive(:warn)
      deduper = build_deduper(clock: clock)

      expect(decisions_client).not_to receive(:decide)
      result = deduper.run(deadline: base + 50)

      expect(result).to eq(expected_counts(merged: 1, incomplete: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(logger).to have_received(:warn).with(hash_including(event: "dedup_sweep_deadline_exceeded"))
    end

    it "keeps the unprocessed tail when the deadline expires mid canonical phase and tolerates a nil logger" do
      clock, base = counting_clock(1)
      deduper = build_deduper(clock: clock, logger: nil)

      expect(decisions_client).not_to receive(:decide)
      result = deduper.run(deadline: base + 50)

      expect(result).to eq(expected_counts(incomplete: 1))
      expect(repo.get_notice(fp("a"))[:status]).to eq("approved")
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
    end

    it "returns partial counts when the deadline expires right after the deterministic phase" do
      seed_notice("c", title: "Athletics Carnival Reminder")
      clock, base = counting_clock(7)
      allow(logger).to receive(:warn)
      deduper = build_deduper(clock: clock)

      expect(decisions_client).not_to receive(:decide)
      result = deduper.run(deadline: base + 50)

      expect(result).to eq(expected_counts(merged: 1, incomplete: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(logger).to have_received(:warn).with(hash_including(event: "dedup_sweep_deadline_exceeded"))
    end

    it "keeps the unprocessed tail when the deadline expires mid deterministic phase" do
      clock, base = counting_clock(4)
      deduper = build_deduper(clock: clock)

      expect(decisions_client).not_to receive(:decide)
      result = deduper.run(deadline: base + 50)

      expect(result).to eq(expected_counts(incomplete: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
    end

    it "does not call Decisions when the deadline expires between batching and resolution" do
      clock, base = counting_clock(6)
      allow(logger).to receive(:warn)
      deduper = build_deduper(clock: clock)

      expect(decisions_client).not_to receive(:decide)
      result = deduper.run(deadline: base + 50)

      expect(result).to eq(expected_counts(incomplete: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(logger).to have_received(:warn).with(hash_including(event: "dedup_sweep_deadline_exceeded"))
    end
  end
end
