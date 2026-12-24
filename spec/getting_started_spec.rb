# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/getting_started"

RSpec.describe SchoolBell::GettingStarted do
  let(:today) { Date.new(2026, 5, 4) }
  let(:ok_newsletter) { { sha256: "n1", status: "ok" } }

  def event(status = "pending", date: "2026-05-20", **extra)
    { status: status, start_date: date }.merge(extra)
  end

  def routine(status = "pending", **extra)
    { status: status }.merge(extra)
  end

  def state(newsletters: [ok_newsletter], notices: [], routines: [], **)
    described_class.state(newsletters: newsletters, notices: notices, routines: routines, today: today, **)
  end

  describe "the current step" do
    it "starts at step 1 with no data" do
      expect(state(newsletters: [])).to include(step: 1, scanned: false)
    end

    it "stays at step 1 when a newsletter scanned but nothing was found" do
      expect(state).to include(step: 1, scanned: true)
    end

    it "does not count a failed scan, even if it saved some events" do
      failed = { sha256: "n1", status: "failed" }

      expect(state(newsletters: [failed], notices: [event])).to include(step: 1, scanned: false)
    end

    it "stays at step 1 for a routine added by hand" do
      expect(state(newsletters: [], routines: [routine])).to include(step: 1)
    end

    it "moves to step 2 once a scan has found an event or a routine" do
      expect(state(notices: [event])).to include(step: 2)
      expect(state(routines: [routine])).to include(step: 2)
    end

    it "moves to step 3 once anything has been added or skipped" do
      expect(state(notices: [event, event("skipped")])).to include(step: 3)
      expect(state(notices: [event, event("approved")])).to include(step: 3)
      expect(state(notices: [event], routines: [routine("synced")])).to include(step: 3)
      expect(state(notices: [event], routines: [routine("skipped")])).to include(step: 3)
    end

    it "stays at step 3 when a rescan fails after events were added" do
      failed = { sha256: "n1", status: "failed" }

      expect(state(newsletters: [failed], notices: [event("approved")])).to include(step: 3)
    end

    it "ignores merged events" do
      expect(state(notices: [event("merged")])).to include(step: 1)
    end

    it "reads string-keyed records" do
      expect(state(newsletters: [{ "status" => "ok" }], notices: [{ "status" => "skipped" }])).to include(step: 3)
    end
  end

  describe "events hidden by the family's words (BL-043)" do
    it "keeps the step, counts only what is visible, and says when the words hide something" do
      hidden = event("approved")

      expect(state(notices: [hidden], visible_notices: [])).to include(step: 3, added: 0, hidden_by_filters: false)
      expect(state(notices: [event], visible_notices: []))
        .to include(step: 2, events_to_review: 0, hidden_by_filters: true, hidden_by_years: false)
    end

    it "counts every year group, but not past events" do
      results = { "upcoming" => "2026-05-20", "past" => "2026-04-01" }.transform_values do |date|
        state(notices: [event(date: date, year_groups: ["Year 5"])], visible_notices: [],
              default_year_groups: ["Year 2"])[:hidden_by_filters]
      end

      expect(results).to eq("upcoming" => true, "past" => false)
    end
  end

  describe "the counts" do
    it "counts what is left to review and what the family has added" do
      result = state(notices: [event, event, event("approved")], routines: [routine, routine("synced")])

      expect(result).to include(events_to_review: 2, routines_to_review: 1, added: 2)
    end

    it "follows the saved year groups and says when they hide something" do
      notices = [event(year_groups: ["Year 5"])]

      expect(state(notices: notices, default_year_groups: ["Year 2"]))
        .to include(step: 2, events_to_review: 0, hidden_by_years: true)
      expect(state(notices: notices, default_year_groups: ["Year 5"]))
        .to include(step: 2, events_to_review: 1, hidden_by_years: false)
    end

    it "leaves out past events without blaming the year groups" do
      expect(state(notices: [event(date: "2026-03-01")], default_year_groups: ["Year 2"]))
        .to include(step: 2, events_to_review: 0, hidden_by_years: false)
    end
  end
end
