# frozen_string_literal: true

require "spec_helper"
require_relative "../support/sanitizer_context"

RSpec.describe SchoolBell::Extraction::Sanitizer do
  include_context "sanitizer fixtures"

  describe "#sanitize" do
    describe "year-drift guard" do
      it "moves last year's date to the newsletter's year, unless the quote shows otherwise" do
        term_four = "Term 4 Week 8 (2026)"
        term_one = "Term 1 Week 5 (2026)"
        rows = [
          ["2025-12-10", term_four, "End of Year Mass on 10 December.", "2026-12-10", false],
          ["2025-12-10", term_four, "End of Year Mass on Thursday 10 December.", "2026-12-10", false],
          ["2025-12-10", term_four, "End of Year Mass on Thursday 10 December", "2026-12-10", false],
          # The weekday fits the year after.
          ["2025-12-10", term_four, "End of Year Mass on Friday 10 December.", "2027-12-10", false],
          # The weekday fits neither year.
          ["2025-12-10", term_four, "End of Year Mass on Monday 10 December.", "2026-12-10", true],
          # These two are ordinary words here, not days.
          ["2025-12-10", term_four, "Students sat the test on 10 December.", "2026-12-10", false],
          ["2025-12-10", term_four, "Carnival on 10 December. Bring a sun hat.", "2026-12-10", false],
          # 29 February has no place in 2026.
          ["2024-02-29", term_one, "Leap Day fun on 29 February.", "2024-02-29", true],
          ["2024-02-29", term_one, "Leap Day fun on Monday 29 February.", "2024-02-29", true],
          # A weekday or year that belongs to something else (#32).
          ["2025-12-10", term_four, "On Friday we farewelled Year 6. End of Year Mass on 10 December.",
           "2026-12-10", true],
          ["2025-12-10", term_four,
           "On Friday we farewelled Year 6 at the assembly and thanked everyone " \
           "before the End of Year Mass on 10 December.", "2026-12-10", true],
          ["2025-12-10", term_four, "Congratulations to the class of 2025. End of Year Mass on 10 December.",
           "2025-12-10", true],
          ["2025-12-10", term_four,
           "Families of the class of 2025 are warmly invited to the End of Year Mass on 10 December.",
           "2025-12-10", true],
          # The year is printed with the date.
          ["2025-12-10", term_four, "End of Year Mass on 10 December 2025.", "2025-12-10", false],
          ["2025-12-10", term_four, "End of Year Mass on 2025-12-10.", "2025-12-10", false]
        ]

        seen = rows.to_h do |date, title, quote, *|
          ev = valid_event.merge("start_date" => date, "end_date" => nil, "deadline" => nil, "source_quote" => quote)
          [quote, sanitize_events([ev], title: title)["events"].first.values_at("start_date", "needs_review")]
        end

        expect(seen).to eq(rows.to_h { |_date, _title, quote, *expected| [quote, expected] })
      end

      it "asks for a check when the year was further out than last year, as a placeholder is" do
        { "2025-12-10" => false, "2024-12-10" => true, "1970-01-01" => true, "0001-01-01" => true }
          .each do |date, needs_review|
          ev = valid_event.merge("start_date" => date, "end_date" => nil, "deadline" => nil,
                                 "source_quote" => "Uniform shop sale")
          event = sanitize_events([ev], title: "Term 4 Week 8 (2026)")["events"].first

          expect(event["start_date"]).to eq("2026#{date[4..]}")
          expect(event["needs_review"]).to be(needs_review), date
        end
      end

      it "doesn't take the school year in 'Year 1' as the printed year of a stand-in date" do
        hats = valid_event.merge("start_date" => "0001-01-01", "end_date" => nil, "deadline" => nil,
                                 "source_quote" => "Year 1 students may order a hat, date to be confirmed")
        excursion = valid_event.merge("start_date" => "2026-12-17", "end_date" => nil, "deadline" => "0001-01-01",
                                      "source_quote" => "Year 1 excursion on 17 December")
        events = sanitize_events([hats, excursion], title: "Term 4 Week 10 (2026)")["events"]

        expect(events.map { |event| event.values_at("start_date", "deadline", "needs_review") })
          .to eq([["2026-01-01", nil, true], ["2026-12-17", "2026-01-01", true]])
      end

      it "moves the end and the reply date with the start only when they share its wrong year" do
        week_five = "Term 4 Week 5 (2026)"
        rows = [
          # A year printed outside a date is kept, but checked (#32).
          ["Term 1 Week 2 (2026)", "Photos from the 2025 Presentation Night.",
           %w[2025-12-10 2025-12-11 2025-12-05], ["2025-12-10", "2025-12-11", "2025-12-05", true]],
          [week_five, "School Camp from 10 to 12 December.",
           %w[2025-12-10 2025-12-12 2025-12-03], ["2026-12-10", "2026-12-12", "2026-12-03", false]],
          [week_five, "Summer Program from 10 December.",
           ["2025-12-10", "2027-01-05", nil], ["2026-12-10", "2027-01-05", nil, false]],
          # The length is kept across New Year (#6).
          [week_five, "Summer Program from 30 December to 2 January.",
           ["2025-12-30", "2026-01-02", nil], ["2026-12-30", "2027-01-02", nil, false]],
          ["Term 1 Week 5 (2026)", "Leap Program on 28 February.",
           ["2024-02-28", "2024-02-29", nil], ["2026-02-28", nil, nil, true]],
          [week_five, "School Camp from 10 December.",
           ["2025-12-10", "2025-12-05", nil], ["2026-12-10", nil, nil, false]]
        ]

        seen = rows.to_h do |title, quote, (first, last, deadline), _|
          ev = valid_event.merge("start_date" => first, "end_date" => last, "deadline" => deadline,
                                 "source_quote" => quote)
          event = sanitize_events([ev], title: title)["events"].first
          [quote, event.values_at("start_date", "end_date", "deadline", "needs_review")]
        end

        expect(seen).to eq(rows.to_h { |_title, quote, _dates, expected| [quote, expected] })
      end

      it "ignores the weekday of another date in the same quote" do
        { "2025-12-10" => "Assembly Friday 4 December, End of Year Mass Thursday 10 December",
          "2025-12-02" => "Rehearsal Thursday 3 December, performance Wednesday 2 December",
          "2025-12-03" => "Lunch Thursday 11am on 3 December" }.each do |date, quote|
          ev = valid_event.merge("start_date" => date, "end_date" => nil, "deadline" => nil, "source_quote" => quote)
          event = sanitize_events([ev], title: "Term 4 Week 8 (2026)")["events"].first

          expect(event.values_at("start_date", "needs_review")).to eq(["2026#{date[4..]}", false]), quote
        end
      end

      it "only moves a date to next year for a weekday printed against that date" do
        { ["2025-12-10", "Assembly 4 December (Friday), Mass 10 December (Thursday)"] => ["2026-12-10", false],
          ["2025-12-10", "Assembly Friday, December 4, Mass Thursday, December 10"] => ["2026-12-10", false],
          ["2025-12-10", "Return notes by Friday for the Mass on 10 December"] => ["2026-12-10", true],
          ["2026-02-05", "Assembly this Friday, photos of the 5 February swim day"] => ["2026-02-05", false],
          ["2026-02-05", "Orientation 5 February (Friday)"] => ["2027-02-05", false],
          ["2025-02-05", "Orientation Friday, February 5"] => ["2027-02-05", false] }.each do |(date, quote), expected|
          ev = valid_event.merge("start_date" => date, "end_date" => nil, "deadline" => nil, "source_quote" => quote)
          event = sanitize_events([ev], title: "Term 4 Week 8 (2026)")["events"].first

          expect(event.values_at("start_date", "needs_review")).to eq(expected), quote
        end
      end

      it "ignores a weekday printed against the same day of another month, or against a time" do
        { "2025-09-14" => "Sports day moved from Tuesday 14 July to Monday 14 September",
          "2025-11-10" => "Moved from Wednesday, June 10 to Tuesday, November 10",
          "2026-11-10" => "Moved from 10 June (Wednesday) to 10 November (Tuesday)",
          "2025-08-03" => "Band is Tuesday 3-4pm from 3 August",
          "2025-08-04" => "Band is Tuesday 4 to 5pm from 4 August",
          "2026-02-05" => "Swimming carnival 5 February, athletics carnival Friday 5 June" }.each do |date, quote|
          ev = valid_event.merge("start_date" => date, "end_date" => nil, "deadline" => nil, "source_quote" => quote)
          event = sanitize_events([ev], title: "Term 4 Week 8 (2026)")["events"].first

          expect(event["start_date"]).to eq("2026#{date[4..]}"), quote
        end
      end

      it "still reads the weekday against a date in a range of days" do
        ["Camp is Monday 1-3 February", "Camp is Monday 1 to Wednesday 3 February",
         "Camp is Monday 1st of February"].each do |quote|
          ev = valid_event.merge("start_date" => "2025-02-01", "end_date" => nil, "deadline" => nil,
                                 "source_quote" => quote)
          event = sanitize_events([ev], title: "Term 4 Week 8 (2026)")["events"].first

          expect(event.values_at("start_date", "needs_review")).to eq(["2027-02-01", false]), quote
        end
      end

      it "keeps a routine's first date in this year however its days are written" do
        { "every Monday and Tuesday from 12 October" => [%w[MO TU], false],
          "every second Tuesday from 12 October" => [%w[TU], true],
          "on Tuesday from 12 October" => [%w[TU], true] }.each do |quote, (days, needs_review)|
          weekly = valid_routine.merge("start_date" => "2025-10-12", "end_date" => nil, "days_of_week" => days,
                                       "effective_label" => "Term 4", "source_quote" => "Sport is #{quote}.")
          routine = sanitize_routines([weekly], title: "Term 4 Week 1 (2026)")["routines"].first

          expect(routine.values_at("start_date", "end_date", "needs_review"))
            .to eq(["2026-10-12", "2026-12-18", needs_review]), quote
        end
      end

      it "doesn't take the day a routine repeats on as the weekday of its first date" do
        { "every Tuesday from 12 October" => ["2026-10-12", true],
          "each Tuesday from 13 October" => ["2026-10-13", false] }.each do |quote, expected|
          day = quote[/\d+/]
          weekly = valid_routine.merge("start_date" => "2025-10-#{day}", "end_date" => nil, "days_of_week" => ["TU"],
                                       "effective_label" => "Term 4", "source_quote" => "Library is #{quote}.")
          routine = sanitize_routines([weekly], title: "Term 4 Week 1 (2026)")["routines"].first

          expect(routine.values_at("start_date", "needs_review")).to eq(expected), quote
        end
      end

      it "moves a deadline that is a year behind its event, and asks for a check" do
        lunch = valid_event.merge("start_date" => "2026-12-17", "end_date" => nil, "deadline" => "2025-12-15",
                                  "source_quote" => "RSVP by 15 December for lunch on 17 December.")
        event = sanitize_events([lunch], title: "Term 4 Week 10 (2026)")["events"].first

        expect(event.values_at("deadline", "needs_review")).to eq(["2026-12-15", true])
      end

      it "asks for a check of last year's deadline when no year puts it before the event" do
        concert = valid_event.merge("start_date" => "2026-12-10", "end_date" => nil, "deadline" => "2025-12-15",
                                    "source_quote" => "Order photos by 15 December from the 10 December concert.")
        event = sanitize_events([concert], title: "Term 4 Week 10 (2026)")["events"].first

        expect(event.values_at("deadline", "needs_review")).to eq(["2025-12-15", true])
      end

      it "keeps a deadline whose year is printed" do
        tour = valid_event.merge("start_date" => "2027-04-14", "end_date" => nil, "deadline" => "2026-03-20",
                                 "source_quote" => "Deposits closed 20 March 2026 for the tour on 14 April 2027.")
        event = sanitize_events([tour], title: "Term 4 Week 10 (2026)")["events"].first

        expect(event.values_at("deadline", "needs_review")).to eq(["2026-03-20", false])
      end

      it "keeps a deadline that is meant to be long before the event" do
        { %w[2027-02-05 2026-12-18] => "Term 4 Week 9 (2026)", %w[2026-11-09 2026-03-01] => "Term 1 Week 4 (2026)",
          %w[2027-09-10 2026-11-01] => "Term 4 Week 2 (2026)" }.each do |(start_date, deadline), title|
          camp = valid_event.merge("start_date" => start_date, "end_date" => nil, "deadline" => deadline,
                                   "source_quote" => "Deposits are due well before camp.")
          event = sanitize_events([camp], title: title)["events"].first

          expect(event.values_at("deadline", "needs_review")).to eq([deadline, false]), deadline
        end
      end

      it "moves a routine's dates by the same rules" do
        term_four = %w[2025-11-09 2025-12-18]
        rows = [
          ["Term 4", term_four, "Library Day is in Term 4.", ["2026-11-09", "2026-12-18", false]],
          ["Term 4", term_four, "Photos from the 2025 Library Day.", ["2025-11-09", "2025-12-18", true]],
          ["Term 4", term_four, "Library Day is every Friday in Term 4.", ["2026-11-09", "2026-12-18", true]],
          # The length is kept across New Year (#6).
          ["Custom", %w[2025-12-30 2026-01-02], "Summer routines from 30 December.",
           ["2026-12-30", "2027-01-02", false]]
        ]

        seen = rows.to_h do |label, (first, last), quote, _|
          routine = valid_routine.merge("effective_label" => label, "start_date" => first, "end_date" => last,
                                        "source_quote" => quote)
          saved = sanitize_routines([routine], title: "Term 4 Week 5 (2026)")["routines"].first
          [quote, saved.values_at("start_date", "end_date", "needs_review")]
        end

        expect(seen).to eq(rows.to_h { |_label, _dates, quote, expected| [quote, expected] })
      end
    end

    describe "using the newsletter's own date" do
      let(:december_event) do
        valid_event.merge(
          "title" => "Carols Evening", "start_date" => "2026-12-10", "end_date" => nil, "deadline" => nil,
          "source_quote" => "Carols Evening on 10 December, 6pm."
        )
      end
      let(:term_routine) do
        valid_routine.merge("effective_label" => "Term 4", "start_date" => nil, "end_date" => nil,
                            "source_quote" => "Library is every Tuesday.")
      end

      before { allow(Date).to receive(:today).and_return(Date.new(2027, 1, 12)) }

      def sanitize_issue(issue_date: nil, title: "Newsletter Term 4 Week 9", **payload)
        sanitizer.sanitize({ "newsletter_title" => title, **payload.transform_keys(&:to_s) }, issue_date: issue_date)
      end

      it "keeps December dates when last year's newsletter is scanned in January" do
        event = sanitize_issue(events: [december_event], issue_date: "2026-12-08")["events"].first

        expect(event).to include("start_date" => "2026-12-10", "needs_review" => false)
      end

      it "uses the publication date Gemini found when the heading has none" do
        event = sanitize_issue(events: [december_event], newsletter_date: "2026-12-08")["events"].first

        expect(event).to include("start_date" => "2026-12-10", "needs_review" => false)
      end

      it "still moves a drifted year to the newsletter's year" do
        drifted = december_event.merge("start_date" => "2025-12-10")
        event = sanitize_issue(events: [drifted], issue_date: "2026-12-08")["events"].first

        expect(event).to include("start_date" => "2026-12-10", "needs_review" => false)
      end

      it "trusts the newsletter's date over a different year in its title" do
        event = sanitize_issue(events: [december_event], issue_date: "2026-12-08",
                               title: "Getting ready for 2027")["events"].first

        expect(event["start_date"]).to eq("2026-12-10")
      end

      it "reads the term in the title when the newsletter prints no date" do
        event = sanitize_issue(events: [december_event])["events"].first

        expect(event).to include("start_date" => "2026-12-10", "needs_review" => false)
      end

      it "keeps this year's dates in a newsletter about next year's Term 1" do
        allow(Date).to receive(:today).and_return(Date.new(2026, 12, 1))
        saved = sanitize_issue(title: "Term 1 Band Enrolment", events: [december_event],
                               routines: [term_routine.merge("effective_label" => "Term 1")])

        expect(saved["events"].first).to include("start_date" => "2026-12-10", "needs_review" => false)
        expect(saved["routines"].first).to include("start_date" => "2027-02-03", "end_date" => "2027-04-09")
      end

      it "gives a routine the term of the past year in the title when that is all there is" do
        [nil, "2026-10-13"].each do |start_date|
          routine = sanitize_issue(routines: [term_routine.merge("start_date" => start_date)],
                                   title: "November 2026 Newsletter")["routines"].first

          expect(routine).to include("start_date" => start_date || "2026-10-12", "end_date" => "2026-12-18")
        end
      end

      it "asks a parent to check a routine whose named term has no known end" do
        dated = term_routine.merge("start_date" => "2027-02-09")
        ["Next term", "Terms 1 and 3"].each do |label|
          routine = sanitize_issue(routines: [dated.merge("effective_label" => label)],
                                   title: "School news")["routines"].first
          expect(routine.values_at("start_date", "end_date", "needs_review")).to eq(["2027-02-09", nil, true]), label
        end
      end

      it "takes the year printed with the term in the title, also months ahead" do
        allow(Date).to receive(:today).and_return(Date.new(2026, 12, 24))
        ["Term 2 2027 Sport Program", "2027 Term 2 Sport Program", "Term Two, 2027"].each do |title|
          routine = sanitize_issue(routines: [term_routine.merge("effective_label" => "Term 2")],
                                   title: title)["routines"].first
          expect(routine).to include("start_date" => "2027-04-29", "end_date" => "2027-07-02"), title
        end
      end

      it "reads a routine's terms in the year printed with the term in the title" do
        [[Date.new(2026, 12, 10), nil], [Date.new(2027, 1, 12), nil],
         [Date.new(2027, 1, 12), "2026-12-10"]].each do |today, issue_date|
          allow(Date).to receive(:today).and_return(today)
          { "All year" => %w[2027-02-03 2027-12-17], "Term 4" => %w[2027-10-11 2027-12-17] }.each do |label, dates|
            routine = sanitize_issue(routines: [term_routine.merge("effective_label" => label)],
                                     title: "Term 1 2027 Newsletter", issue_date: issue_date)["routines"].first
            expect(routine.values_at("start_date", "end_date", "needs_review")).to eq([*dates, false]), label
          end
        end
      end

      it "gives a routine the dates of the term the newsletter means" do
        rows = {
          "Term 4, in its own year" => ["Term 4", "2026-12-08", %w[2026-10-12 2026-12-18]],
          "Term 1, mentioned in December" => ["Term 1", "2026-12-08", %w[2027-02-03 2027-04-09]],
          "Term 3, just ended, in the holidays" => ["Term 3", "2026-09-28", %w[2026-07-20 2026-09-25]]
        }

        seen = rows.transform_values do |label, issue_date, _|
          routine = term_routine.merge("effective_label" => label)
          saved = sanitize_issue(routines: [routine], issue_date: issue_date)["routines"].first
          saved.values_at("start_date", "end_date")
        end

        expect(seen).to eq(rows.transform_values(&:last))
      end

      it "gives 'Next term' the dates of the term after the newsletter's" do
        next_term = term_routine.merge("effective_label" => "Next term")
        { "Term 3 Week 9 (2026)" => ["Term 4", "2026-10-12", "2026-12-18", false],
          "Term 4 Week 9 (2026)" => ["Term 1", "2027-02-03", "2027-04-09", false],
          "School news" => ["Next term", nil, nil, true] }.each do |title, expected|
          routine = sanitize_issue(routines: [next_term], title: title)["routines"].first

          expect(routine.values_at("effective_label", "start_date", "end_date", "needs_review")).to eq(expected), title
        end
        only_an_end = sanitize_issue(routines: [next_term.merge("end_date" => "2027-07-02")], title: "School news")
        expect(only_an_end["routines"].first).to include("start_date" => nil, "needs_review" => true)

        ["Following term", "Upcoming term", "Next school term"].each do |label|
          routine = sanitize_issue(routines: [next_term.merge("effective_label" => label)],
                                   title: "Term 3 Week 9 (2026)")["routines"].first
          expect(routine.values_at("effective_label", "start_date")).to eq(["Term 4", "2026-10-12"]), label
        end
      end

      it "never joins last February's start to next year's Term 1" do
        old_start = term_routine.merge("effective_label" => "Term 1", "start_date" => "2026-02-03")
        routine = sanitize_issue(routines: [old_start], issue_date: "2026-12-08")["routines"].first

        expect(routine).to include("start_date" => "2027-02-03", "end_date" => "2027-04-09", "needs_review" => true)

        { "2027-03-09" => "2027-03-09", "2026-04-02" => "2027-04-09" }.each do |given, saved|
          with_end = sanitize_issue(routines: [old_start.merge("end_date" => given)], issue_date: "2026-12-08")
          expect(with_end["routines"].first).to include("start_date" => "2027-02-03", "end_date" => saved)
        end
      end

      it "keeps the dates of a routine that began before the first day children attend" do
        allow(Date).to receive(:today).and_return(Date.new(2027, 8, 18))
        [["Term 1 Week 1", "2027-01-29", "2027-01-28", "2027-02-12"],
         ["Term 2 Week 1", "2027-04-28", "2027-04-27", "2027-05-07"],
         ["Term 3 Week 5", nil, "2027-05-04", "2027-08-31"]].each do |title, issue_date, start_date, end_date|
          dates = { "start_date" => start_date, "end_date" => end_date }
          lessons = term_routine.merge(dates, "effective_label" => nil)
          routine = sanitize_issue(routines: [lessons], title: title, issue_date: issue_date)["routines"].first

          expect(routine).to include(dates.merge("needs_review" => false)), title
        end
      end

      describe "a date long before the newsletter came out" do
        def december_dates(overrides)
          event = valid_event.merge({ "end_date" => nil, "deadline" => nil }, overrides)
          saved = sanitize_issue(events: [event], issue_date: "2026-12-16")["events"].first
          saved.values_at("start_date", "end_date", "deadline")
        end

        it "moves to next year when only next year's fits the weekday beside it" do
          back = { "start_date" => "2026-02-01", "source_quote" => "Students return on Monday 1 February." }

          expect(december_dates(back)).to eq(["2027-02-01", nil, nil])
          expect(december_dates(back.merge("end_date" => "2026-02-03"))).to eq(["2027-02-01", "2027-02-03", nil])
        end

        it "moves a routine's start too, even when the old one is inside the terms its label names" do
          [["All year", "Band is all year from Wednesday 3 February.", "2026-12-08",
            %w[2026-02-03 2026-12-16], ["2027-02-03", "2027-12-16", false]],
           ["All year", "Band is all year from Tuesday 9 February.", "2027-01-12",
            %w[2026-02-09 2026-12-14], ["2027-02-09", "2027-12-14", false]],
           ["Terms 4 and 1", "Cricket starts on Friday 16 October.", "2026-04-22",
            ["2025-10-16", nil], ["2026-10-16", nil, true]],
           ["Terms 4 and 1", "Cricket started on Friday 16 October.", "2027-02-10",
            ["2026-10-16", nil], ["2026-10-16", "2027-04-09", false]]].each do |label, quote, issued, dates, expected|
            routine = term_routine.merge("effective_label" => label, "source_quote" => quote,
                                         "start_date" => dates.first, "end_date" => dates.last)
            saved = sanitize_issue(routines: [routine], issue_date: issued)["routines"].first

            expect(saved.values_at("start_date", "end_date", "needs_review")).to eq(expected), "#{quote} #{issued}"
          end
        end

        it "moves an older year to next year for a weekday further from the date, and asks for a check" do
          { "2025-02-05" => ["Swimming carnival, Friday 9am, 5 February", ["2027-02-05", true]],
            "2025-02-01" => ["School starts back Monday morning, 1 February", ["2027-02-01", true]],
            "2025-02-13" => ["Swimming carnival, Friday 9am, 13 February", ["2026-02-13", false]],
            "2025-02-12" => ["Carnival: Thursday heats and Friday finals, 12 February", ["2027-02-12", true]],
            "2025-11-30" => ["Concert, Tuesday 6pm, 30 November", ["2026-11-30", true]] }
            .each do |date, (quote, expected)|
            event = valid_event.merge("start_date" => date, "end_date" => nil, "deadline" => nil,
                                      "source_quote" => quote)
            saved = sanitize_issue(events: [event], issue_date: "2026-12-16")["events"].first

            expect(saved.values_at("start_date", "needs_review")).to eq(expected), quote
          end
        end

        it "keeps a reply date that is still to come" do
          camp = { "start_date" => "2026-02-01", "deadline" => "2026-12-18",
                   "source_quote" => "Camp starts on Monday 1 February. Reply by 18 December." }

          expect(december_dates(camp)).to eq(["2027-02-01", nil, "2026-12-18"])
        end

        it "moves an event to next year and asks for a check when its sentence names no weekday" do
          { ["2026-01-29", nil] => "Back on 29 January.", %w[2026-01-29 2026-01-30] => "Orientation, January 29-30",
            ["2026-01-29", ""] => "Bring a sun hat on 29 January.",
            ["2025-01-29", nil] => "Students return on the 29th of January." }.each do |(first, last), quote|
            event = valid_event.merge("start_date" => first, "end_date" => last, "deadline" => nil,
                                      "source_quote" => quote)
            saved = sanitize_issue(events: [event], issue_date: "2026-12-16")["events"].first

            expect(saved.values_at("start_date", "end_date", "needs_review"))
              .to eq(["2027-01-29", ("2027-01-30" if last.to_s != ""), true]), quote
          end
        end

        it "leaves a routine, a date the sentence doesn't print and an event still under way in this year" do
          routine = term_routine.merge("effective_label" => nil, "start_date" => "2026-01-29", "end_date" => nil,
                                       "source_quote" => "Band has run since 29 January.")
          saved = sanitize_issue(routines: [routine], issue_date: "2026-12-16")["routines"].first
          expect(saved["start_date"]).to eq("2026-01-29")

          other_day = { "start_date" => "2026-01-01", "source_quote" => "Hats are on sale." }
          under_way = { "start_date" => "2026-01-29", "end_date" => "2026-12-18",
                        "source_quote" => "Art show, 29 January to 18 December" }
          expect([other_day, under_way].map { |event| december_dates(event).first }).to eq(%w[2026-01-01 2026-01-29])
        end

        it "stays when the weekday fits this year, the year is printed, or it was recent" do
          { "2026-02-13" => "Swimming carnival, Friday 13 February.",
            "2026-02-14" => "Fair, Sat 14 February.", "2026-02-15" => "Fun run, Sun 9am, 15 February.",
            "2026-02-02" => "Back on Tuesday 2 February 2026.", "2026-11-30" => "Concert, Tuesday 30 November." }
            .each do |date, quote|
            expect(december_dates({ "start_date" => date, "source_quote" => quote }).first).to eq(date), quote
          end
        end
      end
    end
  end
end
