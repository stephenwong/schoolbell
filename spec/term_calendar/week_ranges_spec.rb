# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../lib/term_calendar"

RSpec.describe SchoolBell::TermCalendar do
  def dates_for(label, title: "Term 4 Week 5", on: Date.new(2026, 10, 13))
    described_class.resolve_term_dates(effective_label: label, newsletter_title: title, on: on)
                   &.values_at(:start_date, :end_date)
  end

  it "reads the weeks of a term from the first Monday to the last Friday" do
    {
      "Term 4 Weeks 5 to 10" => %w[2026-11-09 2026-12-18],
      "Weeks 5 to 8, Term 4" => %w[2026-11-09 2026-12-04],
      "Weeks 5-8" => %w[2026-11-09 2026-12-04],
      "Term 4 (Weeks 5 – 8)" => %w[2026-11-09 2026-12-04],
      "Week 5 to Week 8" => %w[2026-11-09 2026-12-04],
      "From Week 5 until Week 8" => %w[2026-11-09 2026-12-04],
      "Weeks 5 and 6" => %w[2026-11-09 2026-11-20],
      "Weeks 5 & 6" => %w[2026-11-09 2026-11-20],
      "Week 5 onwards" => %w[2026-11-09 2026-12-18],
      "Term 4 from Week 5" => %w[2026-11-09 2026-12-18],
      "Starting Week 5" => %w[2026-11-09 2026-12-18],
      "Term 4 Weeks 5 to 8, 2026" => %w[2026-11-09 2026-12-04],
      "T4 Weeks 5-8 only" => %w[2026-11-09 2026-12-04],
      "Term Four: Weeks 5 to 8 inclusive" => %w[2026-11-09 2026-12-04],
      "Until Week 8" => %w[2026-10-12 2026-12-04],
      "Until the end of Week 8" => %w[2026-10-12 2026-12-04]
    }.each { |label, expected| expect(dates_for(label)).to eq(expected), label }
  end

  it "stays inside the term, and starts with the children" do
    expect(dates_for("Term 1 Weeks 1 to 3", on: Date.new(2027, 1, 20))).to eq(%w[2027-02-03 2027-02-12])
    expect(dates_for("Term 1 Weeks 8 to 10", on: Date.new(2026, 1, 20))).to eq(%w[2026-03-16 2026-04-02])
  end

  it "uses the term after the newsletter's for next term's weeks" do
    expect(dates_for("Next term, Weeks 2 to 4", title: "Term 3 Week 9", on: Date.new(2026, 9, 1)))
      .to eq(%w[2026-10-19 2026-11-06])
  end

  it "keeps the whole term when the weeks are unclear or the term doesn't have them" do
    ["Week 6", "Even weeks", "Weeks 5, 7 and 9", "Weeks 5 and 9", "Weeks 10 to 5", "Weeks 5 to 12", "Weeks 0 to 5",
     "Week 5 - 10 November", "Weeks 5 to 10 November", "Week 5 to 6pm", "From Week 11",
     "Weeks 1 to 4 and Weeks 7 to 10", "Weeks 1-4, Weeks 7-10", "Weeks 2-4 / 6-8", "Weeks 2-4; 6-8",
     "Weeks 2-4 then 6-8", "Weeks 1 to 4 then from Week 8", "No library until Week 3", "Not until Week 4",
     "Doesn't start until Week 4", "Not from Week 8", "Except Weeks 5 and 6",
     "Weeks 2-4, and 6-8", "Weeks 2-4 plus 6-8", "Weeks 2-4 (and 6-8)", "Weeks 5 to 8 or 9",
     "Library closed until Week 3", "Cancelled from Week 9", "Skipping Weeks 5 and 6", "Weeks 5 and 6 cancelled",
     "From Week 2 to 6", "Weeks 5 to 8 (no training on Mondays)"]
      .each { |label| expect(dates_for(label)).to eq(%w[2026-10-12 2026-12-18]), label }
  end

  it "doesn't take one term's weeks for another's" do
    ["From Term 3 until Week 5 of Term 4", "Term 3 until Week 5, Term 4", "Term 3 until Week 2 next term",
     "Term 3 from Week 5, Term 4"].each do |label|
      expect(dates_for(label, title: "Term 3 Week 3", on: Date.new(2026, 8, 4)))
        .to eq(%w[2026-07-20 2026-09-25]), label
    end
  end

  it "keeps the whole of a term that comes after the weeks" do
    ["Weeks 9-10 & next term", "Weeks 9-10 + Term 1", "Weeks 9-10/Term 1", "Week 9 onwards & next term",
     "From Week 9 - Term 1"].each do |label|
      expect(dates_for(label, title: "Term 4 Week 8", on: Date.new(2026, 11, 3)))
        .to eq(%w[2027-02-03 2027-04-09]), label
    end
  end

  it "keeps the dates of several terms, whose week numbers start again" do
    expect(dates_for("Terms 3 and 4, Weeks 5 to 10", on: Date.new(2026, 7, 20))).to eq(%w[2026-07-20 2026-12-18])
  end
end
