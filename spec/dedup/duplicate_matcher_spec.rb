# frozen_string_literal: true

require "digest"
require "spec_helper"
require_relative "../../lib/ingestion/quota_breaker"
require_relative "../../lib/extraction/open_router_decisions_client"
require_relative "../../lib/dedup/duplicate_matcher"
require_relative "../../lib/security/log_redactor"
require_relative "../support/duplicate_matcher_fixtures"
require_relative "../support/decide_capture_helper"

RSpec.describe SchoolBell::Dedup::DuplicateMatcher do
  include DecideCaptureHelper

  include_context "duplicate matcher fixtures"

  describe ".routine_fingerprint" do
    it "matches Pipeline#routine_fingerprint format" do
      expected = Digest::SHA256.hexdigest("routine:sports uniform day:Year 3,Year 4:TU")
      expect(described_class.routine_fingerprint(base_routine)).to eq(expected)
    end
  end

  describe "structured logging" do
    let(:logger) { instance_double(SchoolBell::Security::LogRedactor) }
    let(:logged_matcher) { described_class.new(decisions_client: decisions_client, enabled: true, logger: logger) }

    it "logs decisions_match info when Decisions API succeeds" do
      stub_decide(decisions_client, "e0_rel" => score_answer(0.95))
      expect(logger).to receive(:info).with(
        hash_including(
          event: "decisions_match",
          unmatched_events: 1,
          unmatched_routines: 0,
          dropped: 0
        )
      )

      run_matcher(logged_matcher, events: [base_event], routines: [], existing_notices: [], existing_routines: [])
    end

    it "logs decisions_fallback warning with error details when Decisions API fails" do
      allow(decisions_client).to receive(:decide)
        .and_raise(SchoolBell::Extraction::DecisionError, "Decisions API error (HTTP 404, NOT_FOUND)")
      expect(logger).to receive(:warn).with(
        hash_including(
          event: "decisions_fallback",
          error_class: "SchoolBell::Extraction::DecisionError",
          error: "Decisions API error (HTTP 404, NOT_FOUND)",
          unmatched_events: 1,
          unmatched_routines: 0
        )
      )

      result = run_matcher(logged_matcher,
                           events: [base_event], routines: [], existing_notices: [], existing_routines: [])
      expect(result[:events].size).to eq(1)
    end
  end

  describe "additional deadline edge cases" do
    it "passes a future deadline through to the decisions client" do
      timed = described_class.new(decisions_client: decisions_client, enabled: true, clock: -> { 1.0 })
      expect(decisions_client).to receive(:decide).once
                                                  .with(hash_including(deadline: 100.0))
                                                  .and_return("e0_rel" => { "score" => 0.95 },
                                                              "e0_dup" => {
                                                                "choice" => "new_item", "confidence" => 0.9
                                                              })
      result = run_matcher(timed,
                           events: [base_event], routines: [], existing_notices: [], existing_routines: [],
                           deadline: 100.0)
      expect(result[:events].first[:action]).to eq(:new)
    end
  end

  describe "ingestion deadline handling" do
    it "skips the Decisions API and uses Ruby fallback when the deadline has elapsed" do
      timed = described_class.new(decisions_client: decisions_client, enabled: true, clock: -> { 100.0 })
      expect(decisions_client).not_to receive(:decide)

      result = run_matcher(timed,
                           events: [base_event], routines: [],
                           existing_notices: [], existing_routines: [], deadline: 50.0)

      expect(result[:events]).to eq([{ event: base_event, fingerprint: SchoolBell::Dedup::Deduper.fingerprint(base_event),
                                       action: :new }])
    end
  end
end
