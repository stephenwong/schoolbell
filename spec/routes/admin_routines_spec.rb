# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

RSpec.describe "SchoolBell /routines routes" do
  include_context "rack app with fake deps"

  let(:csrf_path) { "/routines" }

  let(:routine_fp) { "a" * 64 }
  let(:sample_routine) { FakeDepsHelper::ROUTINE_DEFAULTS.merge(fingerprint: routine_fp, cal_event_id: nil) }
  let(:other_year_routine) do
    {
      fingerprint: "b" * 64,
      title: "Senior Choir",
      year_groups: ["Year 6"],
      days_of_week: ["TH"],
      effective_label: "Term 2",
      start_date: "2026-04-20",
      end_date: "2026-06-26",
      reminder_time: "07:30",
      status: "pending",
      sync_status: "unsynced",
      cal_event_id: nil
    }
  end

  context "when unauthenticated" do
    it "redirects GET /routines to /auth/login" do
      get "/routines"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")
    end

    it "rejects POST /routines with 401" do
      post "/routines", { "title" => "Sport" }
      expect(last_response.status).to eq(401)
    end
  end

  context "when authenticated" do
    before do
      sign_in_via_callback(mocks[:oauth])
      deps[:repo].save_default_year_groups(["Year 2"])
      @seeded_routine = seed_routine(routine_fp, **sample_routine.except(:fingerprint))
      seed_routine(other_year_routine[:fingerprint], **other_year_routine.except(:fingerprint))
    end

    describe "GET /routines" do
      it "shows Routines link in the authenticated navigation bar" do
        get "/routines"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include('href="/routines"')
        expect(last_response.body).to include(">Routines</a>")
      end

      it "renders newsletter source chips for extracted routines only (BL-027)" do
        sha_a = "d" * 64
        sha_b = "e" * 64
        seed_issue(sha_a)
        seed_issue(sha_b, heading: "Newsletter 19th October, Term 4 Week 2", date: "2026-10-19")
        seed_routine("c" * 64, title: "Extracted Band", newsletter_sha256: sha_a,
                               newsletter_sha256s: [sha_a, sha_b])

        get "/routines"
        body = last_response.body

        expect(body).to include(%(class="newsletter-sources"))
        expect(body).to include(%(class="newsletter-source-link is-primary"))
        expect(body).to include(%(href="/newsletters#nl-#{sha_a}"))
        expect(body).to include(%(class="newsletter-source-link is-secondary"))
        expect(body).to include(%(href="/newsletters#nl-#{sha_b}"))
      end

      it "renders the compact primary source link on skipped extracted routines (BL-027)" do
        sha_a = "d" * 64
        seed_issue(sha_a)
        seed_routine("c" * 64, title: "Skipped Band", newsletter_sha256: sha_a, status: "skipped")

        get "/routines?tab=skipped"
        expect(last_response.body).to include(%(class="skipped-source-link"))
        expect(last_response.body).to include(%(href="/newsletters#nl-#{sha_a}"))
      end

      it "preserves the newsletter chip on HTMX routine edit (BL-027)" do
        sha_a = "d" * 64
        seed_issue(sha_a)
        seed_routine("c" * 64, title: "Extracted Band", newsletter_sha256: sha_a)

        post_with_csrf(
          "/routines/#{"c" * 64}/edit",
          { "title" => "Extracted Band Updated", "year_groups" => "Year 2", "days_of_week" => ["TU"],
            "effective_label" => "Term 2", "start_date" => "2026-04-20", "end_date" => "2026-06-26",
            "reminder_time" => "07:00" },
          csrf: csrf, htmx: true
        )

        expect(last_response.status).to eq(200)
        expect(last_response.body).to include(%(class="newsletter-source-link is-primary"))
        expect(last_response.body).to include(%(href="/newsletters#nl-#{sha_a}"))
      end

      it "preserves the compact source link on HTMX routine skip (BL-027 code review)" do
        sha_a = "d" * 64
        seed_issue(sha_a)
        seed_routine("c" * 64, title: "Extracted Band", newsletter_sha256: sha_a)

        post_with_csrf("/routines/#{"c" * 64}/skip", {}, csrf: csrf, htmx: true)

        expect(last_response.status).to eq(200)
        expect(last_response.body).to include(%(class="skipped-source-link"))
        expect(last_response.body).to include(%(href="/newsletters#nl-#{sha_a}"))
      end

      it "auto-filters GET /routines to family year groups by default" do
        get "/routines"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Library Day")
        expect(last_response.body).not_to include("Senior Choir")
        expect(last_response.body).to include('href="/routines?all=1"')
      end

      it "treats canonical whole-school labels like K-6 as matching defaults and ignores substring 'all'" do
        k6_routine = sample_routine.merge(fingerprint: "c" * 64, title: "K6 Sport", year_groups: ["K-6"])
        small_group = other_year_routine.merge(fingerprint: "d" * 64, title: "Small Group",
                                               year_groups: ["Small Group"])
        allow(deps[:repo]).to receive(:list_routines).and_return([k6_routine, small_group])

        get "/routines"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("K6 Sport")
        expect(last_response.body).not_to include("Small Group")
      end

      it "shows all routines when ?all=1 is passed" do
        get "/routines?all=1"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Library Day")
        expect(last_response.body).to include("Senior Choir")
        expect(last_response.body).to include('href="/routines"')
      end

      it "groups routines under chronological term dividers" do
        term4_routine = sample_routine.merge(
          fingerprint: "c" * 64, title: "Term Four Sport",
          effective_label: "Term 4, Weeks 5 to 10",
          start_date: "2026-10-12", end_date: "2026-12-18"
        )
        no_term_routine = sample_routine.merge(
          fingerprint: "d" * 64, title: "No Term Club",
          effective_label: nil, start_date: nil, end_date: nil
        )
        allow(deps[:repo]).to receive(:list_routines)
          .and_return([term4_routine, sample_routine, no_term_routine])

        get "/routines"
        expect(last_response.status).to eq(200)
        body = last_response.body
        expect(body).to include('data-term-divider="term-2026-2"')
        expect(body).to include('data-term-divider="term-2026-4"')
        expect(body).to include('data-term-divider="no-term"')
        expect(body).to include("Term 2 · 2026")
        expect(body).to include("20 Apr – 3 Jul 2026")
        expect(body).to include("Term 4 · 2026")
        expect(body).to include("12 Oct – 18 Dec 2026")
        expect(body).to include("No term set")
        divider2 = body.index('data-term-divider="term-2026-2"')
        article2 = body.index(%(id="routine-#{"a" * 64}"))
        divider4 = body.index('data-term-divider="term-2026-4"')
        article4 = body.index(%(id="routine-#{"c" * 64}"))
        divider_none = body.index('data-term-divider="no-term"')
        article_none = body.index(%(id="routine-#{"d" * 64}"))
        expect([divider2, article2, divider4, article4, divider_none, article_none])
          .to eq([divider2, article2, divider4, article4, divider_none, article_none].sort)
        expect(body).not_to include('id="notice-list"')
        expect(body).not_to include('<span class="section-tag">Term 2</span>')
        expect(body).to include('<span class="section-tag">Term 4, Weeks 5 to 10</span>')
      end

      it "marks the current term divider and card attrs when today is in term" do
        allow(Date).to receive(:today).and_return(Date.new(2026, 11, 2))
        term4_routine = sample_routine.merge(
          effective_label: "Term 4", start_date: "2026-10-12", end_date: "2026-12-18"
        )
        allow(deps[:repo]).to receive(:list_routines).and_return([term4_routine])

        get "/routines?all=1"

        expect(last_response.status).to eq(200)
        expect(last_response.body)
          .to match(/class="week-divider is-current-week"[^>]*data-term-divider="term-2026-4"/)
        expect(last_response.body).to include('class="week-divider-label" role="separator" aria-label="Term 4 · 2026"')
        expect(last_response.body).to include('data-term-current="true"')
      end

      it "discloses kept-until date for an unlinked routine with expires_at (#25)" do
        expiring = sample_routine.merge(expires_at: Time.utc(2027, 6, 15, 12))
        allow(deps[:repo]).to receive(:list_routines).and_return([expiring])

        get "/routines"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Not in calendar")
        expect(last_response.body).to include("kept until 15 Jun")

        linked = expiring.merge(cal_event_id: "cal-1", sync_status: "synced", status: "synced")
        allow(deps[:repo]).to receive(:list_routines).and_return([linked])
        get "/routines"
        expect(last_response.body).not_to include("Not in calendar · kept until")
      end

      it "emits data-year-groups on both routine card branches and year attrs on the toolbar (#73)" do
        get "/routines?all=1"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include('data-year-groups="Year 2"')
        expect(last_response.body).to include('data-year-groups="Year 6"')
        expect(last_response.body).to include('data-default-years="Year 2"')
        expect(last_response.body).to include('data-show-all-years="true"')
      end

      it "shows the Double-check badge for a needs_review routine (#127)" do
        flagged = sample_routine.merge(needs_review: true)
        allow(deps[:repo]).to receive(:list_routines).and_return([flagged])

        get "/routines"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include(%(badge badge-review">Double-check</span>))
      end

      it "does not contain inline script or style attributes" do
        get "/routines"
        expect(last_response.status).to eq(200)
        expect(last_response.body).not_to match(/<script(?![^>]*\bsrc=)/i)
        expect(last_response.body).not_to match(/\bstyle\s*=/i)
      end

      it "shows the reminder time and start date as a parent reads them" do
        get "/routines"
        expect(last_response.body).to include("7:00 AM", "20 Apr")
      end

      it "shows For badges for matching children on routine cards" do
        deps[:repo].save_children([{ name: "Mia", year_group: "Year 2" }])

        get "/routines"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("For Mia")
      end
    end

    describe "POST /routines" do
      it "creates a manual routine via POST /routines and sanitizes params" do
        post_with_csrf(
          "/routines",
          {
            "title" => "<b>Sport Uniform</b>",
            "year_groups" => "Year 2, Year 3",
            "days_of_week" => %w[MO WE INVALID],
            "effective_label" => "Term 2",
            "start_date" => "2026-04-20",
            "end_date" => "2026-06-26",
            "reminder_time" => "07:15"
          },
          csrf: csrf
        )
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/routines")
        expect(deps[:repo].list_routines.find { |routine| routine[:title] == "Sport Uniform" }).to include(
          year_groups: ["Year 2", "Year 3"], days_of_week: %w[MO WE], effective_label: "Term 2",
          start_date: "2026-04-20", end_date: "2026-06-26", reminder_time: "07:15"
        )
      end

      it "shows every year group when the new routine is for other years, so it doesn't seem lost" do
        { "Year 6" => "/routines?all=1", "Year 2" => "/routines" }.each do |years, address|
          post_with_csrf("/routines", { "title" => "Band", "year_groups" => years, "days_of_week" => ["MO"] },
                         csrf: csrf)
          expect(last_response.headers["location"]).to end_with(address)
        end
      end

      it "stays on every year group when the form was opened there" do
        get "/routines?all=1"
        expect(last_response.body).to include('action="/routines?all=1"')

        post_with_csrf("/routines?all=1", { "title" => "Band", "year_groups" => "Year 2", "days_of_week" => ["MO"] },
                       csrf: csrf)
        expect(last_response.headers["location"]).to end_with("/routines?all=1")
      end

      it "rejects creating a routine with no selected weekdays" do
        expect(deps[:repo]).not_to receive(:create_routine)

        post_with_csrf(
          "/routines",
          { "title" => "No Days", "year_groups" => "Year 2", "days_of_week" => [],
            "start_date" => "2026-04-20" },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(422)
        expect(last_response.body).to include("weekday")
      end

      it "saves the evening reminder's time, the usual one if it's blank, or none" do
        saved = {
          "a page without the box" => {}, "blank" => { "evening_time" => "" },
          "a time" => { "evening_time" => "20:15" }, "noon" => { "evening_time" => "12:00" },
          "ticked" => { "evening_time" => "", "no_evening_reminder" => "1" },
          "ticked with an old time" => { "evening_time" => "09:00", "no_evening_reminder" => "1" }
        }.to_h do |name, fields|
          post_with_csrf("/routines", { "title" => name, "days_of_week" => ["MO"] }.merge(fields), csrf: csrf)
          [name, deps[:repo].list_routines.find { |routine| routine[:title] == name }[:evening_time]]
        end

        expect(saved).to eq("a page without the box" => "19:30", "blank" => "19:30", "a time" => "20:15",
                            "noon" => "12:00", "ticked" => "none", "ticked with an old time" => "none")
      end

      it "refuses an evening reminder before noon, or one that isn't a time" do
        expect(deps[:repo]).not_to receive(:create_routine)

        seen = %w[11:59 00:00 25:00].map do |time|
          post_with_csrf("/routines", { "title" => "Band", "days_of_week" => ["MO"], "evening_time" => time },
                         csrf: csrf)
          [last_response.status, last_response.body]
        end
        expect(seen.uniq).to eq([[422, "The evening reminder must be between noon and 11:59 PM"]])
      end

      it "rejects creating a routine whose name is blank once cleaned" do
        expect(deps[:repo]).not_to receive(:create_routine)

        post_with_csrf("/routines", { "title" => " <i></i> ", "days_of_week" => ["MO"] }, csrf: csrf)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to eq("Enter a name")
      end
    end

    describe "POST /routines/:fp/edit" do
      it "rejects POST /routines/:fp/edit with invalid fingerprint" do
        post_with_csrf("/routines/not-a-sha256/edit", { "title" => "Nope" }, csrf: csrf)
        expect(last_response.status).to eq(404)
      end

      it "updates routine fields via POST /routines/:fp/edit and returns HTMX partial" do
        post_with_csrf(
          "/routines/#{routine_fp}/edit",
          {
            "title" => "Library Bag Day",
            "year_groups" => "Year 2",
            "days_of_week" => ["TU"],
            "effective_label" => "Term 2",
            "start_date" => "2026-04-20",
            "end_date" => "2026-06-26",
            "reminder_time" => "06:45"
          },
          csrf: csrf,
          htmx: true
        )
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Library Bag Day")
        expect(last_response.body).to include("06:45")
        expect(deps[:repo].get_routine(routine_fp)).to include(title: "Library Bag Day", reminder_time: "06:45")
      end

      it "rejects editing a routine to a blank name" do
        expect(deps[:repo]).not_to receive(:update_routine_fields)

        post_with_csrf("/routines/#{routine_fp}/edit", { "title" => " ", "days_of_week" => ["TU"] }, csrf: csrf)
        expect(last_response.status).to eq(422)
      end

      it "rejects editing a routine with no selected weekdays" do
        expect(deps[:repo]).not_to receive(:update_routine_fields)
        post_with_csrf(
          "/routines/#{routine_fp}/edit",
          { "title" => "No Days", "year_groups" => "Year 2", "days_of_week" => [],
            "start_date" => "2026-04-20" },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(422)
      end
    end

    describe "POST /routines/:fp/sync" do
      it "syncs a routine, sending the calendar the children it is for" do
        deps[:repo].save_children([{ name: "Mia", year_group: "Year 2" }])
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        expect(mocks[:sync_service]).to receive(:sync_routine) do |payload|
          expect(payload).to include(**@seeded_routine, matching_children: [{ name: "Mia", year_group: "Year 2" }])
          { sync_status: "created", cal_event_id: "cal-r-1", html_link: "https://calendar.google.com/event" }
        end

        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf, htmx: true)

        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Library Day")
        expect(deps[:repo].get_routine(routine_fp))
          .to include(status: "synced", sync_status: "created", cal_event_id: "cal-r-1")
      end

      it "sends the days to skip, and remembers what it sent", :aggregate_failures do
        # Tuesdays in Term 2, 2026, from today on.
        allow(Date).to receive(:today).and_return(Date.new(2026, 5, 1))
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        seed_notice("e" * 64, title: "Pupil Free Day", start_date: "2026-06-09", status: "approved", no_school: true)
        deps[:repo].save_no_school_dates([{ start_date: "2026-05-04", end_date: "2026-05-05" }])
        # A day off counts even when the family's words hide the event.
        deps[:repo].save_hidden_words(["Pupil"], [])
        sent = []
        allow(mocks[:sync_service]).to receive(:sync_routine) do |payload|
          sent << payload[:skip_dates]
          { sync_status: "synced", cal_event_id: "cal-r-1" }
        end
        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf, htmx: true)

        expect(sent.last).to eq(%w[2026-05-05 2026-06-09])
        expect(deps[:repo].get_routine(routine_fp)[:calendar_copy]).to eq(
          days_of_week: ["TU"], start_date: "2026-04-20", end_date: "2026-06-26", reminder_time: "07:00",
          evening_time: "19:30", skip_dates: %w[2026-05-05 2026-06-09], covered_until: "2026-06-26",
          repeats: "weekly", month_week: nil, fortnight_from: nil
        )

        form = { "title" => "Library Day", "days_of_week" => ["TU"], "runs_without_school" => "1",
                 "changed" => "runs_without_school" }
        post_with_csrf("/routines/#{routine_fp}/edit", form, csrf: csrf, htmx: true)
        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf, htmx: true)
        expect(sent.last).to eq([])
        expect(deps[:repo].get_routine(routine_fp)).to include(runs_without_school: true)
      end

      it "doesn't call Google when the days with no school can't be read" do
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        token = csrf
        allow(deps[:repo]).to receive(:list_notices).and_raise("Firestore is down")
        expect(mocks[:sync_service]).not_to receive(:sync_routine)

        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: token, htmx: true)
        expect(last_response.status).to eq(500)
      end

      it "clears stale cal_event_id when syncing a detached routine so it inserts a new event" do
        deps[:repo].update_routine_sync(routine_fp, sync_status: "detached", cal_event_id: "cal-old")
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        expect(mocks[:sync_service]).to receive(:sync_routine) do |payload|
          expect(payload[:cal_event_id]).to be_nil
          { sync_status: "synced", cal_event_id: "cal-new", html_link: nil }
        end

        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Library Day")
        expect(deps[:repo].get_routine(routine_fp))
          .to include(status: "synced", sync_status: "synced", cal_event_id: "cal-new")
      end

      it "offers a routine again when a newsletter changes its days while Google is answering" do
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        allow(mocks[:sync_service]).to receive(:sync_routine) do
          deps[:repo].upsert_routine(routine_fp, sample_routine.slice(:title).merge(days_of_week: ["TH"]))
          { sync_status: "synced", cal_event_id: "cal-r-1", html_link: nil }
        end

        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf, htmx: true)

        expect(deps[:repo].get_routine(routine_fp)).to include(status: "pending", cal_event_id: "cal-r-1")
      end

      it "handles detached sync status via POST /routines/:fp/sync" do
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        allow(mocks[:sync_service]).to receive(:sync_routine).with(hash_including(@seeded_routine)).and_return(
          { sync_status: "detached", cal_event_id: nil, html_link: nil }
        )

        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/routines")
        expect(deps[:repo].get_routine(routine_fp)).to include(status: "pending", sync_status: "detached")
      end

      it "asks the parent to check the routine when Google Calendar rejects it (#126)" do
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        error = SchoolBell::Calendar::SyncError.new("Calendar sync failed", status_code: 400)
        allow(mocks[:sync_service]).to receive(:sync_routine).and_raise(error)

        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to include("check its details")
        expect(last_response.body).not_to include("Reconnect Google Calendar", "/auth/login?reconsent=1")
      end

      it "redirects to reconsent when non-HTMX sync fails with InvalidGrantError" do
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        allow(mocks[:sync_service]).to receive(:sync_routine).and_raise(SchoolBell::Auth::InvalidGrantError, "expired")

        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/auth/login?reconsent=1")
      end

      it "brings back a routine deleted while Google was answering, because Google Calendar has it" do
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        seed_routine(routine_fp, needs_review: true)
        saved = deps[:repo].update_routine_fields(routine_fp, { days_of_week: ["TH"] })
        allow(mocks[:sync_service]).to receive(:sync_routine) do
          deps[:repo].delete_routine(routine_fp)
          { sync_status: "synced", cal_event_id: "cal-r-1", html_link: nil }
        end

        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf, htmx: true)

        expect(last_response.status).to eq(200)
        expect(deps[:repo].get_routine(routine_fp)).to include(
          status: "synced", sync_status: "synced", cal_event_id: "cal-r-1", edited_fields: ["days_of_week"],
          calendar_copy: hash_including(days_of_week: ["TH"], skip_dates: []),
          needs_review: false,
          **saved.slice(:title, :days_of_week, :year_groups, :start_date, :end_date, :source)
        )
      end

      it "doesn't bring a deleted routine back when Google Calendar no longer has it" do
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        allow(mocks[:sync_service]).to receive(:sync_routine) do
          deps[:repo].delete_routine(routine_fp)
          { sync_status: "detached", cal_event_id: nil, html_link: nil }
        end
        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf, htmx: true)

        expect(last_response.status).to eq(404)
        expect(deps[:repo].get_routine(routine_fp)).to be_nil
      end

      it "keeps a parent's own days on a deleted routine it brings back" do
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        deps[:repo].update_routine_fields(routine_fp, { days_of_week: ["WE"] })
        allow(mocks[:sync_service]).to receive(:sync_routine) do
          deps[:repo].delete_routine(routine_fp)
          { sync_status: "synced", cal_event_id: "cal-r-1", html_link: nil }
        end
        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf, htmx: true)

        deps[:repo].upsert_routine(routine_fp, { title: "Library Day", days_of_week: ["TU"] })
        expect(deps[:repo].get_routine(routine_fp)).to include(days_of_week: ["WE"], sync_status: "synced")
      end
    end

    describe "POST /routines/:fp/skip and restore" do
      it "skips a routine, returning a card that still files under its term and year" do
        post_with_csrf("/routines/#{routine_fp}/skip", {}, csrf: csrf, htmx: true)

        expect(last_response.status).to eq(200)
        expect(last_response.body).to include(
          "notice-card-skipped", "Undo", 'data-year-groups="Year 2"', 'data-term-key="term-2026-2"',
          'data-term-label="Term 2 · 2026"', 'data-term-range="20 Apr – 3 Jul 2026"',
          'data-term-sort-key="0|2026-04-20|2"'
        )
        expect(deps[:repo].get_routine(routine_fp)[:status]).to eq("skipped")
      end

      it "restores a skipped routine, returning a card that still files under its term" do
        deps[:repo].update_routine_sync(routine_fp, status: "skipped")

        post_with_csrf("/routines/#{routine_fp}/restore", {}, csrf: csrf, htmx: true)

        expect(last_response.status).to eq(200)
        expect(last_response.body).to include(
          "Add to Calendar", 'data-term-key="term-2026-2"', 'data-term-sort-key="0|2026-04-20|2"'
        )
        expect(deps[:repo].get_routine(routine_fp)[:status]).to eq("pending")
      end

      # Its entry may have been deleted in Google Calendar since.
      it "puts a routine that is still in the calendar back under To review, once" do
        deps[:repo].update_routine_sync(routine_fp, status: "skipped", sync_status: "synced", cal_event_id: "gcal-1")
        post_with_csrf("/routines/#{routine_fp}/restore", {}, csrf: csrf, htmx: true)
        expect(deps[:repo].get_routine(routine_fp)).to include(status: "pending", sync_status: "unsynced",
                                                               cal_event_id: "gcal-1")
        expect(last_response.body).to include("Add to Calendar")

        # The other parent has added it by the time an old page sends Undo.
        added = deps[:repo].update_routine_sync(routine_fp, status: "synced", sync_status: "updated")
        post_with_csrf("/routines/#{routine_fp}/restore", {}, csrf: csrf, htmx: true)
        expect(deps[:repo].get_routine(routine_fp)).to eq(added)
      end

      it "returns 404 when routine fingerprint does not exist" do
        post_with_csrf("/routines/#{"f" * 64}/skip", {}, csrf: csrf)
        expect(last_response.status).to eq(404)
      end

      it "returns 404 when the routine vanishes before an edit, skip or restore lands" do
        %i[update_routine_fields update_routine_sync bring_back_routine].each do |write|
          allow(deps[:repo]).to receive(write).and_raise(SchoolBell::Store::NotFoundError, "gone")
        end

        seen = %w[edit skip restore].to_h do |action|
          params = { "title" => "New Title", "days_of_week" => ["TU"], "start_date" => "2026-04-20" }
          post_with_csrf("/routines/#{routine_fp}/#{action}", params, csrf: csrf, htmx: true)
          [action, [last_response.status, last_response.body]]
        end

        expect(seen).to eq(%w[edit skip restore].to_h { |action| [action, [404, "Routine not found"]] })
      end
    end

    describe "POST /routines/:fp/delete" do
      it "asks first, because a deleted routine can't be brought back" do
        get "/routines"
        expect(last_response.body).to match(%r{<form [^>]*/delete"[^>]*hx-confirm="Permanently delete this routine\?"}m)
      end

      it "refuses to delete a routine linked to Google Calendar and hides its delete form" do
        synced_routine = sample_routine.merge(status: "synced", sync_status: "created", cal_event_id: "cal-r-1")
        allow(deps[:repo]).to receive(:get_routine).with(routine_fp).and_return(synced_routine)
        allow(deps[:repo]).to receive(:list_routines).and_return([synced_routine])
        expect(deps[:repo]).not_to receive(:delete_routine)

        get "/routines?all=1"
        expect(last_response.status).to eq(200)
        expect(last_response.body).not_to include("action=\"/routines/#{routine_fp}/delete\"")

        post_with_csrf("/routines/#{routine_fp}/delete", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to eq(
          "This routine is in Google Calendar. Press Skip to take it out, then Undo, and try again."
        )
      end

      it "deletes a routine, by form or by card" do
        post_with_csrf("/routines/#{routine_fp}/delete", {}, csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/routines")

        post_with_csrf("/routines/#{other_year_routine[:fingerprint]}/delete", {}, csrf: csrf, htmx: true)
        expect([last_response.status, last_response.body]).to eq([200, ""])
        expect(deps[:repo].list_routines).to be_empty
      end
    end
  end
end
