# frozen_string_literal: true

require "spec_helper"
require_relative "../support/sanitizer_context"

RSpec.describe SchoolBell::Extraction::Sanitizer do
  include_context "sanitizer fixtures"

  let(:allowlist_sanitizer) { described_class.new(allowed_url_hosts: ["school.edu.au"]) }

  # The sample dates are in 2026, and dates far from today need a review.
  before { allow(Date).to receive(:today).and_return(Date.new(2026, 6, 15)) }

  def sanitized_action_required(event, client: allowlist_sanitizer)
    sanitize_events([event], client: client)["events"].first["action_required"]
  end

  describe "#sanitize" do
    it "sanitizes a valid extraction payload" do
      result = sanitize_events([valid_event], title: "Term 3 Week 5")

      expect(result["newsletter_title"]).to eq("Term 3 Week 5")
      expect(result["events"].size).to eq(1)
      event = result["events"].first
      expect(event["title"]).to eq("Book Week Parade")
      expect(event["needs_review"]).to be(false)
      expect(event["section_name"]).to eq("Important Dates")
    end

    newsletter_date_today = Date.new(2026, 6, 15)
    [
      ["keeps newsletter_date equal to today", newsletter_date_today.iso8601, newsletter_date_today.iso8601],
      ["keeps newsletter_date exactly 12 months before today",
       (newsletter_date_today << 12).iso8601, (newsletter_date_today << 12).iso8601],
      ["keeps newsletter_date exactly 12 months after today",
       (newsletter_date_today >> 12).iso8601, (newsletter_date_today >> 12).iso8601],
      ["nils newsletter_date one day beyond 12 months before today", (newsletter_date_today << 12) - 1, nil],
      ["nils newsletter_date one day beyond 12 months after today", (newsletter_date_today >> 12) + 1, nil],
      ["nils malformed newsletter_date 12/05/2026", "12/05/2026", nil],
      ["nils invalid newsletter_date 2026-13-01", "2026-13-01", nil],
      ["nils explicit nil newsletter_date", nil, nil],
      ["nils absent newsletter_date", :absent, nil]
    ].each do |label, value, expected|
      it label do
        allow(Date).to receive(:today).and_return(newsletter_date_today)
        payload = { "newsletter_title" => "News", "events" => [] }
        payload["newsletter_date"] = value unless value.equal?(:absent)

        expect(sanitizer.sanitize(payload)["newsletter_date"]).to eq(expected)
      end
    end

    it "strips HTML tags and unallowlisted URLs from text fields" do
      dirty = valid_event.merge(
        "title" => "<script>alert(1)</script><b>Sports</b> Day https://evil.test/phish",
        "location" => "Oval <img src=x onerror=alert(1)> http://bad.example/a",
        "source_quote" => "Click javascript:alert(1) or https://tracker.test/x for info"
      )
      result = sanitize_events([dirty], title: "<h1>News</h1>")

      expect(result["newsletter_title"]).to eq("News")
      event = result["events"].first
      expect(event["title"]).to eq("alert(1)Sports Day")
      expect(event["location"]).to eq("Oval")
      expect(event["source_quote"]).not_to include("javascript:")
      expect(event["source_quote"]).not_to include("https://tracker.test")
    end

    it "keeps brackets that compare numbers, and the words between them" do
      texts = { "title" => "Fun Run: under <5 free, adults >18 $5", "source_quote" => "Under <5 free, >18 $5" }

      expect(sanitize_events([valid_event.merge(texts)])["events"].first).to include(texts)
    end

    it "repeatedly strips nested HTML tags" do
      dirty = valid_event.merge("title" => "<scr<script>ipt>Sports Day")
      result = sanitize_events([dirty])

      expect(result["events"].first["title"]).not_to include("<", ">", "<script")
      expect(result["events"].first["title"]).to eq("iptSports Day")
    end

    it "preserves allowlisted URLs when configured" do
      ev = valid_event.merge("action_required" => "Pay at https://school.edu.au/pay not https://evil.test/pay")

      action = sanitized_action_required(ev)
      expect(action).to include("https://school.edu.au/pay")
      expect(action).not_to include("https://evil.test")
    end

    it "preserves protocol-relative URLs on allowlisted hosts" do
      ev = valid_event.merge("action_required" => "Pay at //school.edu.au/pay today")

      expect(sanitized_action_required(ev)).to include("//school.edu.au/pay")
    end

    it "strips hostless HTTPS URLs even when an allowlist is configured" do
      ev = valid_event.merge("action_required" => "Pay at https:pay today")

      expect(sanitized_action_required(ev)).to eq("Pay at today")
    end

    it "enforces YYYY-MM-DD and HH:MM regexes and drops invalid dates/times" do
      ev = valid_event.merge(
        "end_date" => "2026-13-45",
        "start_time" => "25:99",
        "end_time" => "9:00",
        "deadline" => "next friday"
      )
      result = sanitize_events([ev])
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

      no_date = valid_event.except("start_date")
      result = sanitize_events([bad_date, no_date, blank_title, non_hash], title: "")
      expect(result["newsletter_title"]).to eq("Untitled Newsletter")
      expect(result["events"]).to be_empty
    end

    it "bounds string lengths" do
      ev = valid_event.merge(
        "title" => "A" * 500,
        "source_quote" => "Q" * 1000
      )
      result = sanitize_events([ev], title: "T" * 500)

      expect(result["newsletter_title"].length).to eq(200)
      expect(result["events"].first["title"].length).to eq(200)
      expect(result["events"].first["source_quote"].length).to eq(500)
    end

    [
      ["keeps confidence 0.69 and sets needs_review when < 0.7", 0.69, 0.69, true],
      ["keeps confidence 0.7 without needs_review", 0.7, 0.7, false],
      ["clamps negative confidence to 0.0 and sets needs_review", -0.5, 0.0, true],
      ["clamps confidence above 1.0 to 1.0 without needs_review", 1.8, 1.0, false],
      ["clamps non-numeric confidence to 0.0 and sets needs_review", "high", 0.0, true]
    ].each do |label, input, expected_confidence, expected_review|
      it label do
        event = sanitize_events([valid_event.merge("confidence" => input)])["events"].first

        expect(event["confidence"]).to eq(expected_confidence)
        expect(event["needs_review"]).to be(expected_review)
      end
    end

    it "sanitizes section_name and drops blank values" do
      html_section = valid_event.merge("section_name" => "<h2>Important Dates</h2> https://evil.test/x")
      blank_section = valid_event.merge("section_name" => "   ")
      long_section = valid_event.merge("section_name" => "S" * 150)

      result = sanitize_events([html_section, blank_section, long_section])
      expect(result["events"][0]["section_name"]).to eq("Important Dates")
      expect(result["events"][1]["section_name"]).to be_nil
      expect(result["events"][2]["section_name"].length).to eq(100)
    end

    it "scrubs binary-encoded markup and strips non-HTTPS allowlisted-host URLs" do
      expect(SchoolBell::Extraction::Sanitizer.strip_html_tags("<b>Hi</b>".b)).to eq("Hi")
      ev = valid_event.merge("action_required" => "Pay at https://school.edu.au/pay or http://school.edu.au/plain")
      result = sanitize_events([ev], client: allowlist_sanitizer)
      action = result["events"].first["action_required"]
      expect(action).to include("https://school.edu.au/pay")
      expect(action).not_to include("http://school.edu.au/plain")
    end

    it "strips malformed or hostless URLs even when allowlist is configured" do
      ev = valid_event.merge(
        "action_required" => "See https://[bad-url and https:///nohost",
        "location" => "   "
      )

      result = sanitize_events([ev], client: allowlist_sanitizer)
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

      result = sanitize_events([nan_ev, inf_ev])
      expect(result["events"][0]["confidence"]).to eq(0.0)
      expect(result["events"][1]["confidence"]).to eq(0.0)
    end

    it "raises SanitizationError when top-level payload is not a Hash" do
      expect { sanitizer.sanitize(["invalid"]) }
        .to raise_error(SchoolBell::Extraction::SanitizationError)
    end

    it "clears inverted end_date when end_date is earlier than start_date" do
      ev = valid_event.merge("start_date" => "2026-05-10", "end_date" => "2026-05-08")
      result = sanitize_events([ev])

      expect(result["events"].first["end_date"]).to be_nil
    end

    [
      ["clears same-day end_time when it is before start_time",
       { "start_date" => "2026-08-20", "end_date" => nil, "start_time" => "14:00", "end_time" => "09:00" }, nil],
      ["clears same-day end_time when it equals start_time",
       { "start_date" => "2026-08-20", "end_date" => "2026-08-20", "start_time" => "14:00", "end_time" => "14:00" },
       nil],
      ["preserves earlier end_time on a multi-day event",
       { "start_date" => "2026-08-20", "end_date" => "2026-08-21", "start_time" => "14:00", "end_time" => "09:00" },
       "09:00"]
    ].each do |label, overrides, expected_end_time|
      it label do
        event = sanitize_events([valid_event.merge(overrides)])["events"].first

        expect(event["end_time"]).to eq(expected_end_time)
      end
    end

    it "strips javascript: and data: schemes even when whitespace follows the colon" do
      ev = valid_event.merge("action_required" => "Click javascript: alert(1) or data: text/html,foo")
      result = sanitize_events([ev])

      expect(result["events"].first["action_required"]).not_to include("javascript:")
      expect(result["events"].first["action_required"]).not_to include("data:")
    end

    it "strips bare www. URLs" do
      ev = valid_event.merge("action_required" => "Visit www.evil.example/phish for forms")
      result = sanitize_events([ev])

      expect(result["events"].first["action_required"]).to eq("Visit for forms")
    end

    it "caps events at MAX_EVENTS" do
      many_events = Array.new(120) { |i| valid_event.merge("title" => "Event #{i}") }
      result = sanitize_events(many_events)

      expect(result["events"].size).to eq(described_class::MAX_EVENTS)
      expect(result["events"].size).to eq(100)
    end

    it "strips ASCII control characters and Unicode bidi override characters" do
      ev = valid_event.merge(
        "title" => "Sports\u0000\u0007\u202A Day\u202E\u2066\u2069!",
        "location" => "Hall\u001F\u202B A"
      )
      result = sanitize_events([ev], title: "News\u0008\u202D")

      expect(result["newsletter_title"]).to eq("News")
      expect(result["events"].first["title"]).to eq("Sports Day!")
      expect(result["events"].first["location"]).to eq("Hall A")
    end

    it "defaults routines to an empty array when omitted" do
      result = sanitize_events([])

      expect(result["routines"]).to eq([])
    end

    it "sanitizes a valid routine" do
      allow(Date).to receive(:today).and_return(Date.new(2026, 11, 2))
      result = sanitize_routines([valid_routine], title: "Term 4 Week 5")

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

    it "gives a routine that names its weeks only those weeks, not the whole term" do
      allow(Date).to receive(:today).and_return(Date.new(2026, 11, 10))
      { "Term 4 Weeks 5 to 10" => nil, "Weeks 5 to 10" => nil, "Term 4, Weeks 5-10" => "2026-11-10" }
        .each do |label, start_date|
          sport = valid_routine.merge("effective_label" => label, "start_date" => start_date, "end_date" => nil)
          saved = sanitize_routines([sport], title: "Newsletter 10th November, Term 4 Week 5")["routines"].first

          expect(saved.values_at("effective_label", "start_date", "end_date", "needs_review"))
            .to eq([label, start_date || "2026-11-09", "2026-12-18", false]), label
        end
    end

    it "ends a routine that starts after its named weeks with the term, not never" do
      allow(Date).to receive(:today).and_return(Date.new(2026, 11, 10))
      sport = valid_routine.merge("effective_label" => "Term 4 Weeks 5 to 8", "start_date" => "2026-12-07",
                                  "end_date" => nil)
      saved = sanitize_routines([sport], title: "Newsletter 10th November, Term 4 Week 5")["routines"].first

      expect(saved.values_at("start_date", "end_date")).to eq(%w[2026-12-07 2026-12-18])
    end

    it "uses the terms a routine names, and asks for a check when they have no dates" do
      allow(Date).to receive(:today).and_return(Date.new(2027, 4, 6))
      labels = { "Terms 2 and 3" => ["2027-04-29", "2027-09-24", false], "Terms 1 and 4" => [nil, nil, true] }
      labels.each do |label, expected|
        routine = valid_routine.merge("effective_label" => label, "start_date" => nil, "end_date" => nil)
        saved = sanitize_routines([routine], title: "Term 1 Week 11")["routines"].first

        expect(saved["effective_label"]).to eq(label)
        expect(saved.values_at("start_date", "end_date", "needs_review")).to eq(expected), label
      end
    end

    it "keeps last year's start for a summer sport, and doesn't read year groups as a whole year" do
      allow(Date).to receive(:today).and_return(Date.new(2027, 2, 10))
      labels = { "Terms 4 and 1" => %w[2026-10-12 2027-04-09], "All year" => %w[2027-02-03 2027-12-17],
                 "All year groups" => %w[2027-02-03 2027-04-09],
                 "All Year 3 students" => %w[2027-02-03 2027-04-09] }
      labels.each do |label, expected|
        routine = valid_routine.merge("effective_label" => label, "start_date" => nil, "end_date" => nil)
        saved = sanitize_routines([routine], title: "Term 1 Week 3")["routines"].first

        expect(saved.values_at("start_date", "end_date")).to eq(expected), label
      end
    end

    it "keeps a start inside the terms the label names, and asks for a check of one after them" do
      allow(Date).to receive(:today).and_return(Date.new(2027, 2, 10))
      { "2026-10-13" => ["2027-04-09", false], "2027-10-13" => [nil, true] }.each do |start_date, expected|
        sport = valid_routine.merge("effective_label" => "Terms 4 and 1", "start_date" => start_date,
                                    "end_date" => nil, "source_quote" => "Summer sport is on Tuesdays.")
        saved = sanitize_routines([sport], title: "Term 1 Week 3")["routines"].first

        expect(saved["start_date"]).to eq(start_date)
        expect(saved.values_at("end_date", "needs_review")).to eq(expected), start_date
      end
    end

    it "puts a routine that starts after the newsletter's term in the term it starts in" do
      allow(Date).to receive(:today).and_return(Date.new(2026, 9, 16))
      {
        ["2026-10-13", nil, nil] => ["Term 4", "2026-10-13", "2026-12-18"],
        ["2025-10-13", nil, nil] => ["Term 4", "2026-10-13", "2026-12-18"],
        ["2027-02-09", nil, nil] => ["Term 1", "2027-02-09", "2027-04-09"],
        ["2026-10-13", "2026-12-08", nil] => ["Term 4", "2026-10-13", "2026-12-08"],
        ["2026-10-13", nil, "Weekly"] => %w[Weekly 2026-10-13 2026-12-18],
        ["2026-09-29", nil, nil] => [nil, "2026-09-29", nil],
        ["2026-04-28", nil, nil] => ["Term 3", "2026-04-28", "2026-09-25"]
      }.each do |(start_date, end_date, label), expected|
        routine = valid_routine.merge("effective_label" => label, "start_date" => start_date, "end_date" => end_date,
                                      "days_of_week" => ["TU"], "source_quote" => "Library moves to Tuesdays.")
        saved = sanitize_routines([routine], title: "Term 3 Week 9 (2026)")["routines"].first

        expect(saved.values_at("effective_label", "start_date", "end_date")).to eq(expected), start_date
      end
    end

    it "filters, uppercases, strips, and dedupes days_of_week preserving order" do
      routine = valid_routine.merge("days_of_week" => [" fr ", "SA", "tu", "FR", "SU", "invalid", "mo"])
      result = sanitize_routines([routine])

      expect(result["routines"].first["days_of_week"]).to eq(%w[FR TU MO])
    end

    it "drops routines with non-hash input, blank title, or no valid weekday codes" do
      bad_days = valid_routine.merge("days_of_week" => %w[SA SU XX])
      blank_title = valid_routine.merge("title" => "   ")
      non_hash = "not-a-hash"

      result = sanitize_routines([bad_days, blank_title, non_hash])
      expect(result["routines"]).to be_empty
    end

    it "clears inverted end_date on routines when end_date is earlier than start_date" do
      routine = valid_routine.merge("start_date" => "2026-11-10", "end_date" => "2026-11-08")
      result = sanitize_routines([routine, routine.merge("title" => "Chess Club", "effective_label" => nil)])

      expect(result["routines"]).to all(include("end_date" => nil, "needs_review" => true))
    end

    it "bounds routine text lengths and sets needs_review when confidence < 0.7" do
      routine = valid_routine.merge(
        "title" => "R" * 300,
        "effective_label" => "L" * 200,
        "section_name" => "S" * 200,
        "source_quote" => "Q" * 700,
        "confidence" => 0.5
      )
      result = sanitize_routines([routine])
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
      result = sanitize_routines(many_routines)

      expect(result["routines"].size).to eq(described_class::MAX_ROUTINES)
      expect(result["routines"].size).to eq(50)
    end

    it "falls back to the term end_date when an extracted routine end_date is non-blank but invalid" do
      routine = valid_routine.merge(
        "effective_label" => "Term 4 (2026)", "start_date" => nil, "end_date" => "End of Term 4"
      )
      result = sanitize_routines([routine], title: "Term 4 (2026)")
      r = result["routines"].first
      expect(r["start_date"]).to eq("2026-10-12")
      expect(r["end_date"]).to eq("2026-12-18")
    end

    it "infers routine effective_label, start_date, and end_date from newsletter title term" do
      routine = valid_routine.merge("effective_label" => nil, "start_date" => nil, "end_date" => nil)
      result = sanitize_routines([routine], title: "Wattle Grove Primary School — Term 2 Week 3 (2026)")
      r = result["routines"].first

      expect(r["effective_label"]).to eq("Term 2")
      expect(r["start_date"]).to eq("2026-04-20")
      expect(r["end_date"]).to eq("2026-07-03")
    end

    [
      ["nils and flags a routine end_date when the snapped first occurrence falls after it (#4)",
       "2026-05-04", nil, true],
      ["keeps a routine end_date when the snapped first occurrence falls on it (#4)",
       "2026-05-08", "2026-05-08", false]
    ].each do |label, end_date, expected_end_date, expected_review|
      it label do
        routine = valid_routine.merge(
          "effective_label" => "Custom", "days_of_week" => ["FR"],
          "start_date" => "2026-05-04", "end_date" => end_date,
          "source_quote" => "Friday program.", "confidence" => 0.9
        )
        r = sanitize_routines([routine], title: "News (2026)")["routines"].first

        expect(r["end_date"]).to eq(expected_end_date)
        expect(r["needs_review"]).to be(expected_review)
      end
    end

    it "nils and flags a routine past end_date when start_date is nil and no term start applies (#5)" do
      routine = valid_routine.merge(
        "effective_label" => nil, "start_date" => nil, "end_date" => "2020-01-01",
        "confidence" => 0.9
      )
      result = sanitize_routines([routine])
      r = result["routines"].first

      expect(r["start_date"]).to be_nil
      expect(r["end_date"]).to be_nil
      expect(r["needs_review"]).to be(true)
    end

    [
      ["nils and flags a deadline after the event (#51)", { "deadline" => "2026-08-25" }, nil, true],
      ["keeps a deadline during a multi-day event (#51)",
       { "title" => "Camp", "start_date" => "2026-08-20", "end_date" => "2026-08-22", "deadline" => "2026-08-21" },
       "2026-08-21", false],
      ["keeps a deadline on the event end date (#51)",
       { "title" => "Camp Ends", "start_date" => "2026-08-20", "end_date" => "2026-08-22", "deadline" => "2026-08-22" },
       "2026-08-22", false]
    ].each do |label, overrides, expected_deadline, expected_review|
      it label do
        event = sanitize_events([valid_event.merge(overrides)], title: "Term 3 (2026)")["events"].first

        expect(event["deadline"]).to eq(expected_deadline)
        expect(event["needs_review"]).to be(expected_review)
      end
    end

    it "flags far-future event years beyond anchor+2 while keeping the values (#51)" do
      ev = valid_event.merge("start_date" => "9999-12-31", "end_date" => nil, "deadline" => nil)
      result = sanitize_events([ev], title: "Term 3 (2026)")
      event = result["events"].first

      expect(event["start_date"]).to eq("9999-12-31")
      expect(event["needs_review"]).to be(true)
    end

    it "flags a routine that ends in the far future, as 9999-12-31 usually means no end date" do
      reviews = %w[2028-12-15 9999-12-31].map do |end_date|
        routine = valid_routine.merge("start_date" => "2026-07-21", "end_date" => end_date)
        sanitize_routines([routine], title: "Term 3 (2026)")["routines"].first.values_at("end_date", "needs_review")
      end

      expect(reviews).to eq([["2028-12-15", false], ["9999-12-31", true]])
    end

    it "strips bare domains from text fields (#87)" do
      ev = valid_event.merge(
        "location" => "Hall evil.test/phish",
        "action_required" => "Visit evil.test/phish for forms",
        "source_quote" => "See evil.test/phish now"
      )
      result = sanitize_events([ev])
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
      result = sanitize_events([ev])
      event = result["events"].first

      expect(event["action_required"]).to eq("Email office@school.edu.au or visit for forms")
      expect(event["location"]).to eq("Hall office@school.edu.au")
    end

    it "preserves host-like non-URL text (#87)" do
      ev = valid_event.merge(
        "action_required" => "Bring form.pdf for Year 6. Version 2026.08 e.g. guides on a 3.5km walk"
      )
      result = sanitize_events([ev])

      expect(result["events"].first["action_required"])
        .to eq("Bring form.pdf for Year 6. Version 2026.08 e.g. guides on a 3.5km walk")
    end

    it "keeps sentences and email addresses that look like links" do
      ev = valid_event.merge("action_required" => "Pay by 5pm.No late payments",
                             "source_quote" => "Email jane.citizen@school.example.edu.au")
      event = sanitize_events([ev])["events"].first

      expect(event["action_required"]).to eq("Pay by 5pm. No late payments")
      expect(event["source_quote"]).to eq("Email jane.citizen@school.example.edu.au")
    end

    it "preserves an allowlisted bare host while stripping non-allowlisted bare hosts (#87)" do
      ev = valid_event.merge("action_required" => "Pay at school.edu.au/pay or evil.test/pay")
      action = sanitized_action_required(ev)

      expect(action).to include("school.edu.au/pay")
      expect(action).not_to include("evil.test")
    end
  end
end
