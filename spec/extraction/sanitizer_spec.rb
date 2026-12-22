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
    it "sanitizes a valid extraction payload" do
      result = sanitize_events([valid_event], title: "Term 3 Week 5", client: sanitizer)

      expect(result["newsletter_title"]).to eq("Term 3 Week 5")
      expect(result["events"].size).to eq(1)
      event = result["events"].first
      expect(event["title"]).to eq("Book Week Parade")
      expect(event["needs_review"]).to be(false)
      expect(event["section_name"]).to eq("Important Dates")
    end

    it "keeps a valid in-window newsletter_date and nils malformed, out-of-window, or absent ones" do
      sanitize_with_date = lambda do |value|
        payload = { "newsletter_title" => "News", "events" => [] }
        payload["newsletter_date"] = value unless value.equal?(:absent)
        sanitizer.sanitize(payload)["newsletter_date"]
      end
      today = Date.new(2026, 6, 15)
      allow(Date).to receive(:today).and_return(today)

      expect(sanitize_with_date.call(today.iso8601)).to eq(today.iso8601)
      expect(sanitize_with_date.call((today << 12).iso8601)).to eq((today << 12).iso8601)
      expect(sanitize_with_date.call((today >> 12).iso8601)).to eq((today >> 12).iso8601)
      expect(sanitize_with_date.call((today << 12) - 1)).to be_nil
      expect(sanitize_with_date.call((today >> 12) + 1)).to be_nil
      expect(sanitize_with_date.call("12/05/2026")).to be_nil
      expect(sanitize_with_date.call("2026-13-01")).to be_nil
      expect(sanitize_with_date.call(nil)).to be_nil
      expect(sanitize_with_date.call(:absent)).to be_nil
    end

    it "strips HTML tags and unallowlisted URLs from text fields" do
      dirty = valid_event.merge(
        "title" => "<script>alert(1)</script><b>Sports</b> Day https://evil.test/phish",
        "location" => "Oval <img src=x onerror=alert(1)> http://bad.example/a",
        "source_quote" => "Click javascript:alert(1) or https://tracker.test/x for info"
      )
      result = sanitize_events([dirty], title: "<h1>News</h1>", client: sanitizer)

      expect(result["newsletter_title"]).to eq("News")
      event = result["events"].first
      expect(event["title"]).to eq("alert(1)Sports Day")
      expect(event["location"]).to eq("Oval")
      expect(event["source_quote"]).not_to include("javascript:")
      expect(event["source_quote"]).not_to include("https://tracker.test")
    end

    it "repeatedly strips nested HTML tags" do
      dirty = valid_event.merge("title" => "<scr<script>ipt>Sports Day")
      result = sanitize_events([dirty], title: "News", client: sanitizer)

      expect(result["events"].first["title"]).not_to include("<", ">", "<script")
      expect(result["events"].first["title"]).to eq("iptSports Day")
    end

    it "preserves allowlisted URLs when configured" do
      custom_sanitizer = described_class.new(allowed_url_hosts: ["school.edu.au"])
      ev = valid_event.merge("action_required" => "Pay at https://school.edu.au/pay not https://evil.test/pay")

      result = sanitize_events([ev], title: "News", client: custom_sanitizer)
      action = result["events"].first["action_required"]
      expect(action).to include("https://school.edu.au/pay")
      expect(action).not_to include("https://evil.test")
    end

    it "preserves protocol-relative URLs on allowlisted hosts" do
      custom_sanitizer = described_class.new(allowed_url_hosts: ["school.edu.au"])
      ev = valid_event.merge("action_required" => "Pay at //school.edu.au/pay today")

      result = sanitize_events([ev], title: "News", client: custom_sanitizer)

      expect(result["events"].first["action_required"]).to include("//school.edu.au/pay")
    end

    it "strips hostless HTTPS URLs even when an allowlist is configured" do
      custom_sanitizer = described_class.new(allowed_url_hosts: ["school.edu.au"])
      ev = valid_event.merge("action_required" => "Pay at https:pay today")

      result = sanitize_events([ev], title: "News", client: custom_sanitizer)

      expect(result["events"].first["action_required"]).to eq("Pay at today")
    end

    it "enforces YYYY-MM-DD and HH:MM regexes and drops invalid dates/times" do
      ev = valid_event.merge(
        "end_date" => "2026-13-45",
        "start_time" => "25:99",
        "end_time" => "9:00",
        "deadline" => "next friday"
      )
      result = sanitize_events([ev], title: "News", client: sanitizer)
      event = result["events"].first

      expect(event["end_date"]).to be_nil
      expect(event["start_time"]).to be_nil
      expect(event["end_time"]).to be_nil
      expect(event["deadline"]).to be_nil
    end

    it "drops events with invalid or missing start_date or blank title" do
      bad_date = valid_event.merge("start_date" => "20/08/2026")
      blank_title = valid_event.merge("title" => "   ")
      non_hash = "not-a-hash"

      result = sanitize_events([bad_date, blank_title, non_hash], title: "", client: sanitizer)
      expect(result["newsletter_title"]).to eq("Untitled Newsletter")
      expect(result["events"]).to be_empty
    end

    it "bounds string lengths" do
      ev = valid_event.merge(
        "title" => "A" * 500,
        "source_quote" => "Q" * 1000
      )
      result = sanitize_events([ev], title: "T" * 500, client: sanitizer)

      expect(result["newsletter_title"].length).to eq(200)
      expect(result["events"].first["title"].length).to eq(200)
      expect(result["events"].first["source_quote"].length).to eq(500)
    end

    it "clamps confidence to 0.0..1.0 and sets needs_review when < 0.7" do
      low = valid_event.merge("confidence" => 0.69)
      negative = valid_event.merge("confidence" => -0.5)
      above_one = valid_event.merge("confidence" => 1.8)
      invalid = valid_event.merge("confidence" => "high")

      result = sanitize_events([low, negative, above_one, invalid], title: "News", client: sanitizer)
      events = result["events"]

      expect(events[0]["confidence"]).to eq(0.69)
      expect(events[0]["needs_review"]).to be(true)

      expect(events[1]["confidence"]).to eq(0.0)
      expect(events[1]["needs_review"]).to be(true)

      expect(events[2]["confidence"]).to eq(1.0)
      expect(events[2]["needs_review"]).to be(false)

      expect(events[3]["confidence"]).to eq(0.0)
      expect(events[3]["needs_review"]).to be(true)
    end

    it "sanitizes section_name and drops blank values" do
      html_section = valid_event.merge("section_name" => "<h2>Important Dates</h2> https://evil.test/x")
      blank_section = valid_event.merge("section_name" => "   ")
      long_section = valid_event.merge("section_name" => "S" * 150)

      result = sanitize_events([html_section, blank_section, long_section], title: "News", client: sanitizer)
      expect(result["events"][0]["section_name"]).to eq("Important Dates")
      expect(result["events"][1]["section_name"]).to be_nil
      expect(result["events"][2]["section_name"].length).to eq(100)
    end

    it "scrubs binary-encoded markup and strips non-HTTPS allowlisted-host URLs" do
      expect(SchoolBell::Extraction::Sanitizer.strip_html_tags("<b>Hi</b>".b)).to eq("Hi")
      custom = described_class.new(allowed_url_hosts: ["school.edu.au"])
      ev = valid_event.merge("action_required" => "Pay at https://school.edu.au/pay or http://school.edu.au/plain")
      result = sanitize_events([ev], title: "News", client: custom)
      action = result["events"].first["action_required"]
      expect(action).to include("https://school.edu.au/pay")
      expect(action).not_to include("http://school.edu.au/plain")
    end

    it "strips malformed or hostless URLs even when allowlist is configured" do
      custom_sanitizer = described_class.new(allowed_url_hosts: ["school.edu.au"])
      ev = valid_event.merge(
        "action_required" => "See https://[bad-url and https:///nohost",
        "location" => "   "
      )

      result = sanitize_events([ev], title: "News", client: custom_sanitizer)
      event = result["events"].first
      expect(event["action_required"]).to eq("See and")
      expect(event["location"]).to be_nil
    end

    it "scrubs invalid UTF-8 bytes in nested payload strings and keys without raising" do
      bad = "Bad\xFF".dup.force_encoding(Encoding::UTF_8)
      invalid = "\xFF".dup.force_encoding(Encoding::UTF_8)
      ev = valid_event.merge("title" => "Parade#{bad}", "location" => "Hall#{bad}",
                             "start_time" => "09:15#{invalid}", "end_time" => "10:30#{invalid}")
      routine = valid_routine.merge("title" => "Library#{bad}")
      raw = { "newsletter_title" => "News#{bad}", "events" => [ev], "routines" => [routine],
              "unknown#{bad}" => bad }

      result = sanitizer.sanitize(raw)
      expect(result["newsletter_title"]).to eq("NewsBad")
      expect(result["events"].first["title"]).to eq("ParadeBad")
      expect(result["events"].first["location"]).to eq("HallBad")
      expect(result["events"].first["start_time"]).to eq("09:15")
      expect(result["routines"].first["title"]).to eq("LibraryBad")
    end

    it "handles non-finite confidence values safely" do
      nan_ev = valid_event.merge("confidence" => Float::NAN)
      inf_ev = valid_event.merge("confidence" => Float::INFINITY)

      result = sanitize_events([nan_ev, inf_ev], title: "News", client: sanitizer)
      expect(result["events"][0]["confidence"]).to eq(0.0)
      expect(result["events"][1]["confidence"]).to eq(0.0)
    end

    it "raises SanitizationError when top-level payload is not a Hash" do
      expect { sanitizer.sanitize(["invalid"]) }
        .to raise_error(SchoolBell::Extraction::SanitizationError)
    end

    it "clears inverted end_date when end_date is earlier than start_date" do
      ev = valid_event.merge("start_date" => "2026-05-10", "end_date" => "2026-05-08")
      result = sanitize_events([ev], title: "News", client: sanitizer)

      expect(result["events"].first["end_date"]).to be_nil
    end

    it "clears same-day end_time when it is not after start_time but preserves multi-day earlier end_time" do
      same_day = valid_event.merge("start_date" => "2026-08-20", "end_date" => nil,
                                   "start_time" => "14:00", "end_time" => "09:00")
      equal = valid_event.merge("start_date" => "2026-08-20", "end_date" => "2026-08-20",
                                "start_time" => "14:00", "end_time" => "14:00")
      multi_day = valid_event.merge("start_date" => "2026-08-20", "end_date" => "2026-08-21",
                                    "start_time" => "14:00", "end_time" => "09:00")

      result = sanitize_events([same_day, equal, multi_day], title: "News", client: sanitizer)
      expect(result["events"][0]["end_time"]).to be_nil
      expect(result["events"][1]["end_time"]).to be_nil
      expect(result["events"][2]["end_time"]).to eq("09:00")
    end

    it "strips javascript: and data: schemes even when whitespace follows the colon" do
      ev = valid_event.merge("action_required" => "Click javascript: alert(1) or data: text/html,foo")
      result = sanitize_events([ev], title: "News", client: sanitizer)

      expect(result["events"].first["action_required"]).not_to include("javascript:")
      expect(result["events"].first["action_required"]).not_to include("data:")
    end

    it "strips bare www. URLs" do
      ev = valid_event.merge("action_required" => "Visit www.evil.example/phish for forms")
      result = sanitize_events([ev], title: "News", client: sanitizer)

      expect(result["events"].first["action_required"]).to eq("Visit for forms")
    end

    it "caps events at MAX_EVENTS" do
      many_events = Array.new(120) { |i| valid_event.merge("title" => "Event #{i}") }
      result = sanitizer.sanitize("newsletter_title" => "News", "events" => many_events)

      expect(result["events"].size).to eq(described_class::MAX_EVENTS)
      expect(result["events"].size).to eq(100)
    end

    it "strips ASCII control characters and Unicode bidi override characters" do
      ev = valid_event.merge(
        "title" => "Sports\u0000\u0007\u202A Day\u202E\u2066\u2069!",
        "location" => "Hall\u001F\u202B A"
      )
      result = sanitize_events([ev], title: "News\u0008\u202D", client: sanitizer)

      expect(result["newsletter_title"]).to eq("News")
      expect(result["events"].first["title"]).to eq("Sports Day!")
      expect(result["events"].first["location"]).to eq("Hall A")
    end

    it "defaults routines to an empty array when omitted" do
      result = sanitize_events([], title: "News", client: sanitizer)

      expect(result["routines"]).to eq([])
    end

    it "sanitizes a valid routine" do
      result = sanitizer.sanitize(
        "newsletter_title" => "Term 4 Week 5",
        "events" => [],
        "routines" => [valid_routine]
      )

      expect(result["routines"].size).to eq(1)
      routine = result["routines"].first
      expect(routine["title"]).to eq("Library Day")
      expect(routine["year_groups"]).to eq(["Year 3", "Year 4"])
      expect(routine["days_of_week"]).to eq(%w[TU TH])
      expect(routine["effective_label"]).to eq("Term 4, Weeks 5 to 10")
      expect(routine["start_date"]).to eq("2026-11-09")
      expect(routine["end_date"]).to eq("2026-12-18")
      expect(routine["source_quote"]).to eq("Year 3 and 4 have Library Day on Tuesdays and Thursdays.")
      expect(routine["section_name"]).to eq("Reminders")
      expect(routine["confidence"]).to eq(0.9)
      expect(routine["needs_review"]).to be(false)
    end

    it "filters, uppercases, strips, and dedupes days_of_week preserving order" do
      routine = valid_routine.merge("days_of_week" => [" fr ", "SA", "tu", "FR", "SU", "invalid", "mo"])
      result = sanitize_routines([routine], title: "News", client: sanitizer)

      expect(result["routines"].first["days_of_week"]).to eq(%w[FR TU MO])
    end

    it "drops routines with non-hash input, blank title, or no valid weekday codes" do
      bad_days = valid_routine.merge("days_of_week" => %w[SA SU XX])
      blank_title = valid_routine.merge("title" => "   ")
      non_hash = "not-a-hash"

      result = sanitizer.sanitize(
        "newsletter_title" => "News",
        "events" => [],
        "routines" => [bad_days, blank_title, non_hash]
      )
      expect(result["routines"]).to be_empty
    end

    it "clears inverted end_date on routines when end_date is earlier than start_date" do
      routine = valid_routine.merge("start_date" => "2026-11-10", "end_date" => "2026-11-08")
      result = sanitize_routines([routine], title: "News", client: sanitizer)

      expect(result["routines"].first["end_date"]).to be_nil
    end

    it "bounds routine text lengths and sets needs_review when confidence < 0.7" do
      routine = valid_routine.merge(
        "title" => "R" * 300,
        "effective_label" => "L" * 200,
        "section_name" => "S" * 200,
        "source_quote" => "Q" * 700,
        "confidence" => 0.5
      )
      result = sanitize_routines([routine], title: "News", client: sanitizer)
      r = result["routines"].first

      expect(r["title"].length).to eq(200)
      expect(r["effective_label"].length).to eq(100)
      expect(r["section_name"].length).to eq(100)
      expect(r["source_quote"].length).to eq(500)
      expect(r["confidence"]).to eq(0.5)
      expect(r["needs_review"]).to be(true)
    end

    it "caps routines at MAX_ROUTINES" do
      many_routines = Array.new(65) { |i| valid_routine.merge("title" => "Routine #{i}") }
      result = sanitizer.sanitize("newsletter_title" => "News", "events" => [], "routines" => many_routines)

      expect(result["routines"].size).to eq(described_class::MAX_ROUTINES)
      expect(result["routines"].size).to eq(50)
    end

    it "falls back to the term end_date when an extracted routine end_date is non-blank but invalid" do
      routine = valid_routine.merge(
        "effective_label" => "Term 4 (2026)", "start_date" => nil, "end_date" => "End of Term 4"
      )
      result = sanitizer.sanitize(
        "newsletter_title" => "Term 4 (2026)", "events" => [], "routines" => [routine]
      )
      r = result["routines"].first
      expect(r["start_date"]).to eq("2026-10-12")
      expect(r["end_date"]).to eq("2026-12-18")
    end

    it "infers routine effective_label, start_date, and end_date from newsletter title term" do
      routine = valid_routine.merge("effective_label" => nil, "start_date" => nil, "end_date" => nil)
      result = sanitizer.sanitize(
        "newsletter_title" => "Wattle Grove Primary School — Term 2 Week 3 (2026)",
        "events" => [],
        "routines" => [routine]
      )
      r = result["routines"].first

      expect(r["effective_label"]).to eq("Term 2")
      expect(r["start_date"]).to eq("2026-04-20")
      expect(r["end_date"]).to eq("2026-07-03")
    end

    describe "year-drift guard" do
      it "shifts a past-year start_date to the newsletter anchor year when source_quote omits the year" do
        ev = valid_event.merge(
          "start_date" => "2025-12-10",
          "end_date" => nil,
          "deadline" => nil,
          "source_quote" => "End of Year Mass on 10 December."
        )
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)", client: sanitizer)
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
        result = sanitize_events([ev], title: "Term 1 Week 2 (2026)", client: sanitizer)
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
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)", client: sanitizer)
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
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)", client: sanitizer)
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
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)", client: sanitizer)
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
        result = sanitize_events([ev], title: "Term 4 Week 5 (2026)", client: sanitizer)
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
        result = sanitize_events([ev], title: "Term 1 Week 5 (2026)", client: sanitizer)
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
        result = sanitize_events([ev], title: "Term 1 Week 5 (2026)", client: sanitizer)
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
        result = sanitize_events([ev], title: "Term 4 Week 5 (2026)", client: sanitizer)
        event = result["events"].first

        expect(event["start_date"]).to eq("2026-12-10")
        expect(event["end_date"]).to eq("2027-01-05")
      end

      it "shifts a past-year routine start_date and end_date to the newsletter anchor year" do
        routine = valid_routine.merge(
          "effective_label" => "Term 4", "start_date" => "2025-11-09", "end_date" => "2025-12-18",
          "source_quote" => "Library Day is in Term 4."
        )
        result = sanitizer.sanitize(
          "newsletter_title" => "Term 4 Week 5 (2026)", "events" => [], "routines" => [routine]
        )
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
        result = sanitizer.sanitize(
          "newsletter_title" => "Term 4 Week 5 (2026)", "events" => [], "routines" => [routine]
        )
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
        result = sanitizer.sanitize(
          "newsletter_title" => "Term 4 Week 5 (2026)", "events" => [], "routines" => [routine]
        )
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
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)", client: sanitizer)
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
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)", client: sanitizer)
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
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)", client: sanitizer)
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
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)", client: sanitizer)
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
        result = sanitize_events([ev], title: "Term 4 Week 5 (2026)", client: sanitizer)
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
        result = sanitizer.sanitize(
          "newsletter_title" => "Term 4 Week 5 (2026)", "events" => [], "routines" => [routine]
        )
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
        result = sanitize_events([ev], title: "Term 1 Week 5 (2026)", client: sanitizer)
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
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)", client: sanitizer)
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
        result = sanitize_events([ev], title: "Term 4 Week 8 (2026)", client: sanitizer)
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
        result = sanitize_events([ev], title: "Term 4 Week 5 (2026)", client: sanitizer)
        event = result["events"].first

        expect(event["start_date"]).to eq("2026-12-10")
        expect(event["end_date"]).to be_nil
        expect(event["needs_review"]).to be(false)
      end
    end

    it "nils and flags a routine end_date when the snapped first occurrence falls after it (#4)" do
      routine = valid_routine.merge(
        "effective_label" => "Custom", "days_of_week" => ["FR"],
        "start_date" => "2026-05-04", "end_date" => "2026-05-04",
        "source_quote" => "Friday program.", "confidence" => 0.9
      )
      boundary = valid_routine.merge(
        "effective_label" => "Custom", "days_of_week" => ["FR"],
        "start_date" => "2026-05-04", "end_date" => "2026-05-08",
        "source_quote" => "Friday program.", "confidence" => 0.9
      )
      result = sanitizer.sanitize(
        "newsletter_title" => "News (2026)", "events" => [], "routines" => [routine, boundary]
      )

      expect(result["routines"][0]["end_date"]).to be_nil
      expect(result["routines"][0]["needs_review"]).to be(true)
      expect(result["routines"][1]["end_date"]).to eq("2026-05-08")
      expect(result["routines"][1]["needs_review"]).to be(false)
    end

    it "nils and flags a routine past end_date when start_date is nil and no term start applies (#5)" do
      routine = valid_routine.merge(
        "effective_label" => nil, "start_date" => nil, "end_date" => "2020-01-01",
        "confidence" => 0.9
      )
      result = sanitize_routines([routine], title: "News", client: sanitizer)
      r = result["routines"].first

      expect(r["start_date"]).to be_nil
      expect(r["end_date"]).to be_nil
      expect(r["needs_review"]).to be(true)
    end

    it "nils and flags a deadline after the event but keeps one during a multi-day event (#51)" do
      after = valid_event.merge("deadline" => "2026-08-25")
      during = valid_event.merge(
        "title" => "Camp", "start_date" => "2026-08-20", "end_date" => "2026-08-22",
        "deadline" => "2026-08-21"
      )
      on_end = valid_event.merge(
        "title" => "Camp Ends", "start_date" => "2026-08-20", "end_date" => "2026-08-22",
        "deadline" => "2026-08-22"
      )
      result = sanitize_events([after, during, on_end], title: "Term 3 (2026)", client: sanitizer)

      expect(result["events"][0]["deadline"]).to be_nil
      expect(result["events"][0]["needs_review"]).to be(true)
      expect(result["events"][1]["deadline"]).to eq("2026-08-21")
      expect(result["events"][1]["needs_review"]).to be(false)
      expect(result["events"][2]["deadline"]).to eq("2026-08-22")
      expect(result["events"][2]["needs_review"]).to be(false)
    end

    it "flags far-future event years beyond anchor+2 while keeping the values (#51)" do
      ev = valid_event.merge("start_date" => "9999-12-31", "end_date" => nil, "deadline" => nil)
      result = sanitize_events([ev], title: "Term 3 (2026)", client: sanitizer)
      event = result["events"].first

      expect(event["start_date"]).to eq("9999-12-31")
      expect(event["needs_review"]).to be(true)
    end

    it "strips bare domains from text fields (#87)" do
      ev = valid_event.merge(
        "location" => "Hall evil.test/phish",
        "action_required" => "Visit evil.test/phish for forms",
        "source_quote" => "See evil.test/phish now"
      )
      result = sanitize_events([ev], title: "News", client: sanitizer)
      event = result["events"].first

      expect(event["location"]).to eq("Hall")
      expect(event["action_required"]).to eq("Visit for forms")
      expect(event["source_quote"]).to eq("See now")
    end

    it "preserves multi-label email addresses while stripping bare hosts" do
      ev = valid_event.merge(
        "action_required" => "Email office@school.edu.au or visit evil.test/phish for forms",
        "location" => "Hall office@school.edu.au"
      )
      result = sanitize_events([ev], title: "News", client: sanitizer)
      event = result["events"].first

      expect(event["action_required"]).to eq("Email office@school.edu.au or visit for forms")
      expect(event["location"]).to eq("Hall office@school.edu.au")
    end

    it "preserves host-like non-URL text (#87)" do
      ev = valid_event.merge(
        "action_required" => "Bring form.pdf for Year 6. Version 2026.08 e.g. guides on a 3.5km walk"
      )
      result = sanitize_events([ev], title: "News", client: sanitizer)

      expect(result["events"].first["action_required"])
        .to eq("Bring form.pdf for Year 6. Version 2026.08 e.g. guides on a 3.5km walk")
    end

    it "preserves an allowlisted bare host while stripping non-allowlisted bare hosts (#87)" do
      custom_sanitizer = described_class.new(allowed_url_hosts: ["school.edu.au"])
      ev = valid_event.merge("action_required" => "Pay at school.edu.au/pay or evil.test/pay")
      result = sanitize_events([ev], title: "News", client: custom_sanitizer)
      action = result["events"].first["action_required"]

      expect(action).to include("school.edu.au/pay")
      expect(action).not_to include("evil.test")
    end
  end
end
