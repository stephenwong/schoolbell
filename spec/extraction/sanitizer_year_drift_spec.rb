# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/extraction/sanitizer"

RSpec.describe SchoolBell::Extraction::Sanitizer do
  let(:sanitizer) { described_class.new }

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
    client.sanitize("newsletter_title" => title, "events" => events)
  end

  def sanitize_routines(routines, title: "News", client: sanitizer)
    client.sanitize("newsletter_title" => title, "events" => [], "routines" => routines)
  end

  describe "#sanitize" do
    describe "year-drift guard" do
      it "shifts a past-year start_date to the newsletter anchor year when source_quote omits the year" do
        ev = valid_event.merge(
          "start_date" => "2025-12-10",
          "end_date" => nil,
          "deadline" => nil,
          "source_quote" => "End of Year Mass on 10 December."
        )
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2026-12-10")
        expect(event["needs_review"]).to be(false)
      end

      it "preserves a past-year date when source_quote explicitly mentions that year" do
        ev = valid_event.merge(
          "start_date" => "2025-12-10",
          "end_date" => "2025-12-11",
          "deadline" => "2025-12-05",
          "source_quote" => "Photos from the 2025 Presentation Night."
        )
        result = sanitize_events([ev], title: "Term 1 Week 2 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2025-12-10")
        expect(event["end_date"]).to eq("2025-12-11")
        expect(event["deadline"]).to eq("2025-12-05")
        # Year mention is not inside a textual date phrase, so it is preserved but flagged (#32).
        expect(event["needs_review"]).to be(true)
      end

      it "verifies a weekday named in source_quote against anchor_year" do
        ev = valid_event.merge(
          "start_date" => "2025-12-10",
          "end_date" => nil,
          "deadline" => nil,
          "source_quote" => "End of Year Mass on Thursday 10 December."
        )
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2026-12-10")
        expect(event["needs_review"]).to be(false)
      end

      it "shifts to anchor_year + 1 when the quoted weekday matches the following year instead" do
        ev = valid_event.merge(
          "start_date" => "2025-12-10",
          "end_date" => nil,
          "deadline" => nil,
          "source_quote" => "End of Year Mass on Friday 10 December."
        )
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2027-12-10")
        expect(event["needs_review"]).to be(false)
      end

      it "shifts to anchor_year and marks needs_review when the quoted weekday matches neither year" do
        ev = valid_event.merge(
          "start_date" => "2025-12-10",
          "end_date" => nil,
          "deadline" => nil,
          "source_quote" => "End of Year Mass on Monday 10 December."
        )
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2026-12-10")
        expect(event["needs_review"]).to be(true)
      end

      it "applies the same year shift to end_date and deadline when they share the drifted past year" do
        ev = valid_event.merge(
          "start_date" => "2025-12-10",
          "end_date" => "2025-12-12",
          "deadline" => "2025-12-03",
          "source_quote" => "School Camp from 10 to 12 December."
        )
        result = sanitize_events([ev], title: "Term 4 Week 5 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2026-12-10")
        expect(event["end_date"]).to eq("2026-12-12")
        expect(event["deadline"]).to eq("2026-12-03")
        expect(event["needs_review"]).to be(false)
      end

      it "leaves Feb 29 unshifted and marks needs_review when the target year is not a leap year" do
        ev = valid_event.merge(
          "start_date" => "2024-02-29",
          "end_date" => nil,
          "deadline" => nil,
          "source_quote" => "Leap Day fun on 29 February."
        )
        result = sanitize_events([ev], title: "Term 1 Week 5 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2024-02-29")
        expect(event["needs_review"]).to be(true)
      end

      it "leaves Feb 29 with a weekday unshifted and marks needs_review when anchor year is not a leap year" do
        ev = valid_event.merge(
          "start_date" => "2024-02-29",
          "end_date" => nil,
          "deadline" => nil,
          "source_quote" => "Leap Day fun on Monday 29 February."
        )
        result = sanitize_events([ev], title: "Term 1 Week 5 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2024-02-29")
        expect(event["needs_review"]).to be(true)
      end

      it "keeps end_date unchanged when it is in a different year than the drifted start_date" do
        ev = valid_event.merge(
          "start_date" => "2025-12-10",
          "end_date" => "2027-01-05",
          "deadline" => nil,
          "source_quote" => "Summer Program from 10 December."
        )
        result = sanitize_events([ev], title: "Term 4 Week 5 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2026-12-10")
        expect(event["end_date"]).to eq("2027-01-05")
      end

      it "shifts a past-year routine start_date and end_date to the newsletter anchor year" do
        routine = valid_routine.merge(
          "effective_label" => "Term 4", "start_date" => "2025-11-09", "end_date" => "2025-12-18",
          "source_quote" => "Library Day is in Term 4."
        )
        result = sanitize_routines([routine], title: "Term 4 Week 5 (2026)")
        r = result["routines"].first
        expect(r["start_date"]).to eq("2026-11-09")
        expect(r["end_date"]).to eq("2026-12-18")
        expect(r["needs_review"]).to be(false)
      end

      it "preserves a past-year routine date when the source_quote explicitly mentions that year" do
        routine = valid_routine.merge(
          "effective_label" => "Term 4", "start_date" => "2025-11-09", "end_date" => "2025-12-18",
          "source_quote" => "Photos from the 2025 Library Day."
        )
        result = sanitize_routines([routine], title: "Term 4 Week 5 (2026)")
        r = result["routines"].first
        expect(r["start_date"]).to eq("2025-11-09")
        expect(r["end_date"]).to eq("2025-12-18")
        # Year mention is not inside a textual date phrase, so it is preserved but flagged (#32).
        expect(r["needs_review"]).to be(true)
      end

      it "marks a drifted routine needs_review when the quoted weekday matches neither year" do
        routine = valid_routine.merge(
          "effective_label" => "Term 4", "start_date" => "2025-11-09", "end_date" => "2025-12-18",
          "source_quote" => "Library Day is every Friday in Term 4."
        )
        result = sanitize_routines([routine], title: "Term 4 Week 5 (2026)")
        r = result["routines"].first
        expect(r["start_date"]).to eq("2026-11-09")
        expect(r["end_date"]).to eq("2026-12-18")
        expect(r["needs_review"]).to be(true)
      end

      it "ignores an incidental weekday in a preceding sentence and flags the anchor shift (#32)" do
        ev = valid_event.merge(
          "start_date" => "2025-12-10",
          "end_date" => nil,
          "deadline" => nil,
          "source_quote" => "On Friday we farewelled Year 6. End of Year Mass on 10 December."
        )
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2026-12-10")
        expect(event["needs_review"]).to be(true)
      end

      it "ignores an incidental weekday far from the date mention in the same sentence (#32)" do
        ev = valid_event.merge(
          "start_date" => "2025-12-10",
          "end_date" => nil,
          "deadline" => nil,
          "source_quote" => "On Friday we farewelled Year 6 at the assembly and thanked everyone " \
                            "before the End of Year Mass on 10 December."
        )
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2026-12-10")
        expect(event["needs_review"]).to be(true)
      end

      it "preserves but flags a past year mentioned outside the textual date phrase (#32)" do
        ev = valid_event.merge(
          "start_date" => "2025-12-10",
          "end_date" => nil,
          "deadline" => nil,
          "source_quote" => "Congratulations to the class of 2025. End of Year Mass on 10 December."
        )
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2025-12-10")
        expect(event["needs_review"]).to be(true)
      end

      it "preserves a past year unflagged when it sits inside the textual date phrase (#32)" do
        ev = valid_event.merge(
          "start_date" => "2025-12-10",
          "end_date" => nil,
          "deadline" => nil,
          "source_quote" => "End of Year Mass on 10 December 2025."
        )
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2025-12-10")
        expect(event["needs_review"]).to be(false)
      end

      it "delta-shifts a cross-year end_date only when it would fall before the corrected start (#6)" do
        ev = valid_event.merge(
          "start_date" => "2025-12-30",
          "end_date" => "2026-01-02",
          "deadline" => nil,
          "source_quote" => "Summer Program from 30 December to 2 January."
        )
        result = sanitize_events([ev], title: "Term 4 Week 5 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2026-12-30")
        expect(event["end_date"]).to eq("2027-01-02")
        expect(event["needs_review"]).to be(false)
      end

      it "delta-shifts a cross-year routine end_date when it would fall before the corrected start (#6)" do
        routine = valid_routine.merge(
          "effective_label" => "Custom", "start_date" => "2025-12-30", "end_date" => "2026-01-02",
          "source_quote" => "Summer routines from 30 December."
        )
        result = sanitize_routines([routine], title: "Term 4 Week 5 (2026)")
        r = result["routines"].first

        expect(r["start_date"]).to eq("2026-12-30")
        expect(r["end_date"]).to eq("2027-01-02")
        expect(r["needs_review"]).to be(false)
      end

      it "flags and nils a Feb 29 end_date that cannot be delta-shifted to a non-leap year (#6)" do
        ev = valid_event.merge(
          "start_date" => "2024-02-28",
          "end_date" => "2024-02-29",
          "deadline" => nil,
          "source_quote" => "Leap Program on 28 February."
        )
        result = sanitize_events([ev], title: "Term 1 Week 5 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2026-02-28")
        expect(event["end_date"]).to be_nil
        expect(event["needs_review"]).to be(true)
      end

      it "preserves a past-year date unflagged when the quote prints that year as an ISO date" do
        ev = valid_event.merge(
          "start_date" => "2025-12-10",
          "end_date" => nil,
          "deadline" => nil,
          "source_quote" => "End of Year Mass on 2025-12-10."
        )
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2025-12-10")
        expect(event["needs_review"]).to be(false)
      end

      it "verifies a quoted weekday near the date mention even when the quote has no sentence terminator" do
        ev = valid_event.merge(
          "start_date" => "2025-12-10",
          "end_date" => nil,
          "deadline" => nil,
          "source_quote" => "End of Year Mass on Thursday 10 December"
        )
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2026-12-10")
        expect(event["needs_review"]).to be(false)
      end

      it "drops an end_date that was already before the drifted start_date in the original year" do
        ev = valid_event.merge(
          "start_date" => "2025-12-10",
          "end_date" => "2025-12-05",
          "deadline" => nil,
          "source_quote" => "School Camp from 10 December."
        )
        result = sanitize_events([ev], title: "Term 4 Week 5 (2026)")
        event = result["events"].first

        expect(event["start_date"]).to eq("2026-12-10")
        expect(event["end_date"]).to be_nil
        expect(event["needs_review"]).to be(false)
      end
    end
  end
end
