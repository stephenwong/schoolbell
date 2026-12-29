# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/view_helpers"

RSpec.describe SchoolBell::ViewHelpers::CardSearchText do
  let(:children) { [{ name: "Mia", year_group: "Year 3" }, { name: "Jack", year_group: "Year 5" }] }
  let(:newsletters) do
    { "sha-a" => { sha256: "sha-a", newsletter_heading_date: "2026-10-12", newsletter_heading: "Term 4 Week 1" },
      "sha-b" => { sha256: "sha-b", newsletter_title: "Term 4 Week 9 Newsletter" } }
  end

  def fields(text)
    text.split(" | ")
  end

  describe ".event" do
    def event(**attrs)
      record = { title: "Swimming Carnival", start_date: "2026-10-28" }.merge(attrs)
      fields(described_class.event(record, children: children, newsletters_by_sha: newsletters))
    end

    it "covers what the card says, with dates in full" do
      expect(event(location: "Aquatic Centre", section_name: "Sport", action_required: "Return the note",
                   deadline: "2026-10-21", source_quote: "Bring a gold coin", year_groups: ["Year 3"]))
        .to eq(["Swimming Carnival", "Aquatic Centre", "Sport", "Return the note", "Bring a gold coin", "Year 3",
                "Mia", "Wednesday 28 October 2026", "Term 4 · Week 3", "Wednesday 21 October 2026"])
    end

    it "includes other mentions once, with symbol or string keys" do
      mentions = [{ quote: "Bring a gold coin", section_name: "Sport" },
                  { "quote" => "Sunscreen please", "section_name" => "Reminders" }]
      result = event(source_quote: "Bring a gold coin", section_name: "Sport", mentions: mentions)

      expect(result).to include("Sunscreen please", "Reminders")
      expect(result.count("Bring a gold coin")).to eq(1)
    end

    it "includes every day and week of an event up to 14 days long" do
      result = event(start_date: "2026-10-12", end_date: "2026-10-23")

      expect(result).to include("Monday 12 October 2026", "Tuesday 20 October 2026", "Friday 23 October 2026",
                                "Term 4 · Week 1", "Term 4 · Week 2")
    end

    it "includes only the first and last days of a longer event" do
      result = event(start_date: "2026-10-12", end_date: "2026-11-13")

      expect(result).to include("Monday 12 October 2026", "Friday 13 November 2026")
      expect(result.grep(/2026/).size).to eq(2)
    end

    it "uses the start date alone when the end date is missing, invalid or earlier" do
      [nil, "soon", "2026-10-01"].each do |end_date|
        expect(event(end_date: end_date).grep(/2026/)).to eq(["Wednesday 28 October 2026"])
      end
    end

    it "names a source newsletter by its date only, and leaves undated ones out" do
      result = event(newsletter_sha256: "sha-a", newsletter_sha256s: %w[sha-a sha-b sha-gone])

      expect(result).to include("12 October 2026")
      expect(result.join(" ")).not_to match(/Week 1\b|Week 9/)
    end

    it "copes with a bare record, string keys and a true/false action" do
      expect(fields(described_class.event({ "title" => "Photo day", "action_required" => true })))
        .to eq(["Photo day", "Date TBC"])
    end
  end

  describe ".routine" do
    def routine(**attrs)
      record = { title: "Library Day" }.merge(attrs)
      fields(described_class.routine(record, children: children, newsletters_by_sha: newsletters))
    end

    it "covers the title, quote, full weekdays, years, children, dates, term and newsletter date" do
      expect(routine(source_quote: "Bring a library bag", days_of_week: %w[TU fr], year_groups: ["Year 5"],
                     effective_label: "Term 4", start_date: "2026-10-13", end_date: "2026-12-18",
                     newsletter_sha256: "sha-a"))
        .to eq(["Library Day", "Bring a library bag", "Tuesday", "Friday", "Year 5", "Jack",
                "13 October 2026", "18 December 2026", "Term 4 · 2026", "Term 4", "12 October 2026"])
    end

    it "finds a routine by how often it is on, unless that is every week" do
      said = [{}, { repeats: "fortnightly" }, { repeats: "monthly", month_week: 1 }].map do |fields|
        routine(days_of_week: ["TU"], **fields) - routine
      end

      expect(said).to eq([["Tuesday"], ["Tuesday", "Fortnightly", "Every second Tuesday"],
                          ["Tuesday", "Monthly", "First Tuesday of the month"]])
    end

    # Every school term ends on a Friday, so "friday" would find every routine.
    it "leaves the weekday out of the start and end dates" do
      expect(routine(start_date: "2026-10-13", end_date: "2026-12-18").join(" ")).not_to match(/day (13|18) /)
    end

    it "keeps a custom label and skips the no-term placeholder" do
      expect(routine(effective_label: "Winter season")).to include("Winter season")
      expect(routine.join(" ")).not_to include("No term set")
    end
  end
end
