# frozen_string_literal: true

require_relative "../../lib/extraction/sanitizer"

RSpec.shared_context "sanitizer fixtures" do
  let(:sanitizer) { SchoolBell::Extraction::Sanitizer.new }

  let(:valid_event) do
    {
      "title" => "Book Week Parade",
      "start_date" => "2026-08-20",
      "end_date" => "2026-08-20",
      "start_time" => "09:15",
      "end_time" => "10:30",
      "all_day" => false,
      "year_groups" => ["Kindergarten", "Year 1"],
      "location" => "School Hall",
      "action_required" => "Bring costume",
      "deadline" => "2026-08-18",
      "confidence" => 0.85,
      "source_quote" => "Book Week Parade starts 9:15am in the Hall.",
      "section_name" => "Important Dates"
    }
  end

  let(:valid_routine) do
    {
      "title" => "Library Day",
      "year_groups" => ["Year 3", "Year 4"],
      "days_of_week" => %w[TU TH],
      "effective_label" => "Term 4, Weeks 5 to 10",
      "start_date" => "2026-11-09",
      "end_date" => "2026-12-18",
      "source_quote" => "Year 3 and 4 have Library Day on Tuesdays and Thursdays.",
      "section_name" => "Reminders",
      "confidence" => 0.9
    }
  end

  def sanitize_events(events, title: "News", client: sanitizer)
    client.sanitize({ "newsletter_title" => title, "events" => events })
  end

  def sanitize_routines(routines, title: "News", client: sanitizer)
    client.sanitize({ "newsletter_title" => title, "events" => [], "routines" => routines })
  end
end
