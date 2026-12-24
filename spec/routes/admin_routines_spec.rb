# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

RSpec.describe "SchoolBell /routines routes" do
  include_context "rack app with fake deps"

  let(:csrf_path) { "/routines" }

  let(:routine_fp) { "a" * 64 }
  let(:sample_routine) do
    {
      fingerprint: routine_fp,
      title: "Library Day",
      year_groups: ["Year 2"],
      days_of_week: ["TU"],
      effective_label: "Term 2",
      start_date: "2026-04-20",
      end_date: "2026-06-26",
      reminder_time: "07:00",
      status: "pending",
      sync_status: "unsynced",
      cal_event_id: nil
    }
  end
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
        deps[:repo].save_newsletter(sha_a, { status: "ok", newsletter_title: "Title A",
                                             newsletter_heading: "Newsletter 12th October, Term 4 Week 1",
                                             newsletter_heading_date: "2026-10-12",
                                             newsletter_date: "2026-10-12" })
        deps[:repo].save_newsletter(sha_b, { status: "ok", newsletter_title: "Title B",
                                             newsletter_heading: "Newsletter 19th October, Term 4 Week 2",
                                             newsletter_heading_date: "2026-10-19",
                                             newsletter_date: "2026-10-19" })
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
        deps[:repo].save_newsletter(sha_a, { status: "ok", newsletter_title: "Title A",
                                             newsletter_heading: "Newsletter 12th October, Term 4 Week 1",
                                             newsletter_heading_date: "2026-10-12",
                                             newsletter_date: "2026-10-12" })
        seed_routine("c" * 64, title: "Skipped Band", newsletter_sha256: sha_a, status: "skipped")

        get "/routines?tab=skipped"
        expect(last_response.body).to include(%(class="skipped-source-link"))
        expect(last_response.body).to include(%(href="/newsletters#nl-#{sha_a}"))
      end

      it "preserves the newsletter chip on HTMX routine edit (BL-027)" do
        sha_a = "d" * 64
        deps[:repo].save_newsletter(sha_a, { status: "ok", newsletter_title: "Title A",
                                             newsletter_heading: "Newsletter 12th October, Term 4 Week 1",
                                             newsletter_heading_date: "2026-10-12",
                                             newsletter_date: "2026-10-12" })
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
        deps[:repo].save_newsletter(sha_a, { status: "ok", newsletter_title: "Title A",
                                             newsletter_heading: "Newsletter 12th October, Term 4 Week 1",
                                             newsletter_heading_date: "2026-10-12",
                                             newsletter_date: "2026-10-12" })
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
        expect(last_response.body).to include('data-term-current="true"')
      end

      it "guards the manual create form against double-submit (#71)" do
        get "/routines"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("data-busy-form")
        expect(last_response.body).to include('data-busy-label="Saving…"')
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

      it "renders routines with Events-style cards, unified toolbar, and styled edit drawers" do
        get "/routines"
        expect(last_response.status).to eq(200)
        body = last_response.body

        expect(body).to include('class="notice-media"')
        expect(body).to include('class="date-tile')
        expect(body).to include('class="event-icon"')
        expect(body).to include("data-edit-toggle")
        expect(body).to include("data-edit-drawer")
        expect(body).to include('class="form-field')
        expect(body).to include("7:00 AM")
        expect(body).to include("20 Apr")
        expect(body).not_to include('class="edit-details"')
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
        expect(deps[:repo]).to receive(:create_routine) do |attrs|
          expect(attrs["title"]).to eq("Sport Uniform")
          expect(attrs["year_groups"]).to eq(["Year 2", "Year 3"])
          expect(attrs["days_of_week"]).to eq(%w[MO WE])
          expect(attrs["effective_label"]).to eq("Term 2")
          expect(attrs["start_date"]).to eq("2026-04-20")
          expect(attrs["end_date"]).to eq("2026-06-26")
          expect(attrs["reminder_time"]).to eq("07:15")
          sample_routine.merge(title: "Sport Uniform")
        end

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
        updated = sample_routine.merge(title: "Library Bag Day", reminder_time: "06:45")
        expect(deps[:repo]).to receive(:update_routine_fields).with(
          routine_fp,
          hash_including("title" => "Library Bag Day", "reminder_time" => "06:45")
        ).and_return(updated)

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

      it "returns 404 when the routine vanishes before an edit-save lands" do
        allow(deps[:repo]).to receive(:update_routine_fields)
          .and_raise(SchoolBell::Store::NotFoundError, "Routine #{routine_fp} not found")

        post_with_csrf(
          "/routines/#{routine_fp}/edit",
          { "title" => "New Title", "days_of_week" => ["TU"], "start_date" => "2026-04-20" },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(404)
        expect(last_response.body).to include("Routine not found")
      end
    end

    describe "POST /routines/:fp/sync" do
      def expect_sync_persist_failure_log(fingerprint:, cal_event_id:)
        expect(deps[:logger]).to have_received(:error).with(hash_including(
                                                              event: "calendar_sync_persist_failed",
                                                              fingerprint: fingerprint,
                                                              cal_event_id: cal_event_id,
                                                              error_class: "RuntimeError"
                                                            ))
      end

      def stub_sync_error(error)
        allow(mocks[:sync_service]).to receive(:sync_routine).and_raise(error)
      end

      it "passes matching_children to the calendar sync service on routine sync" do
        deps[:repo].save_children([{ name: "Mia", year_group: "Year 2" }])
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        expect(mocks[:sync_service]).to receive(:sync_routine) do |payload|
          expect(payload[:matching_children]).to eq([{ name: "Mia", year_group: "Year 2" }])
          { sync_status: "synced", cal_event_id: "cal-r-2", html_link: nil }
        end
        synced = sample_routine.merge(status: "synced", cal_event_id: "cal-r-2", sync_status: "synced")
        allow(deps[:repo]).to receive(:update_routine_sync).and_return(synced)

        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
      end

      it "syncs a routine via POST /routines/:fp/sync" do
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        allow(mocks[:sync_service]).to receive(:sync_routine).with(hash_including(@seeded_routine)).and_return(
          { sync_status: "created", cal_event_id: "cal-r-1", html_link: "https://calendar.google.com/event" }
        )
        synced = sample_routine.merge(status: "synced", cal_event_id: "cal-r-1", sync_status: "created")
        expect(deps[:repo]).to receive(:update_routine_sync).with(
          routine_fp, status: "synced", cal_event_id: "cal-r-1", sync_status: "created", sent: @seeded_routine
        ).and_return(synced)

        post_with_csrf(
          "/routines/#{routine_fp}/sync",
          {},
          csrf: csrf,
          htmx: true
        )
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Library Day")
      end

      it "clears stale cal_event_id when syncing a detached routine so it inserts a new event" do
        detached_routine = sample_routine.merge(sync_status: "detached", cal_event_id: "cal-old")
        allow(deps[:repo]).to receive(:get_routine).with(routine_fp).and_return(detached_routine)
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        expect(mocks[:sync_service]).to receive(:sync_routine) do |payload|
          expect(payload[:cal_event_id]).to be_nil
          { sync_status: "synced", cal_event_id: "cal-new", html_link: nil }
        end
        synced = detached_routine.merge(status: "synced", cal_event_id: "cal-new", sync_status: "synced")
        expect(deps[:repo]).to receive(:update_routine_sync).with(
          routine_fp, status: "synced", cal_event_id: "cal-new", sync_status: "synced", sent: detached_routine
        ).and_return(synced)

        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Library Day")
      end

      it "handles detached sync status via POST /routines/:fp/sync" do
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        allow(mocks[:sync_service]).to receive(:sync_routine).with(hash_including(@seeded_routine)).and_return(
          { sync_status: "detached", cal_event_id: nil, html_link: nil }
        )
        detached = sample_routine.merge(sync_status: "detached")
        expect(deps[:repo]).to receive(:update_routine_sync).with(
          routine_fp, sync_status: "detached", sent: @seeded_routine
        ).and_return(detached)

        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/routines")
      end

      it "logs the fingerprint and returned cal_event_id when persisting a routine sync fails" do
        stub_refresh_access_token(mocks[:oauth], access_token: "tok")
        allow(mocks[:sync_service]).to receive(:sync_routine)
          .and_return({ sync_status: "synced", cal_event_id: "cal-orphan", html_link: nil })
        allow(deps[:repo]).to receive(:update_routine_sync).and_raise(RuntimeError, "firestore unavailable")
        allow(deps[:logger]).to receive(:error)

        post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(500)
        expect_sync_persist_failure_log(fingerprint: routine_fp, cal_event_id: "cal-orphan")
      end

      [
        { description: "returns 401 reconnect when routine SyncError carries a 401 status_code",
          error: lambda {
            SchoolBell::Calendar::SyncError.new("Calendar sync failed: SchoolBell::Calendar::CalendarClient::Error",
                                                status_code: 401)
          },
          status: 401, includes: ["Reconnect Google Calendar"], excludes: [] },
        { description: "returns 422 asking to check the routine details when SyncError carries a 400 status_code " \
                       "(#126)",
          error: lambda {
            SchoolBell::Calendar::SyncError.new("Calendar sync failed: SchoolBell::Calendar::CalendarClient::Error",
                                                status_code: 400)
          },
          status: 422, includes: ["check its details"],
          excludes: ["Reconnect Google Calendar", "/auth/login?reconsent=1"] }
      ].each do |row|
        it row[:description] do
          stub_refresh_access_token(mocks[:oauth], access_token: "tok")
          stub_sync_error(row[:error].call)

          post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf, htmx: true)
          expect(last_response.status).to eq(row[:status])
          row[:includes].each { |fragment| expect(last_response.body).to include(fragment) }
          row[:excludes].each { |fragment| expect(last_response.body).not_to include(fragment) }
        end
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
      it "carries term data attrs on the skipped card returned by HTMX skip" do
        skipped = sample_routine.merge(status: "skipped")
        allow(deps[:repo]).to receive(:update_routine_sync).with(routine_fp, status: "skipped").and_return(skipped)

        post_with_csrf("/routines/#{routine_fp}/skip", {}, csrf: csrf, htmx: true)

        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("notice-card-skipped")
        expect(last_response.body).to include('data-term-key="term-2026-2"')
        expect(last_response.body).to include('data-term-label="Term 2 · 2026"')
        expect(last_response.body).to include('data-term-range="20 Apr – 3 Jul 2026"')
        expect(last_response.body).to include('data-term-sort-key="0|2026-04-20|2"')
      end

      it "carries term data attrs on the active card returned by HTMX restore" do
        restored = sample_routine.merge(status: "pending")
        allow(deps[:repo]).to receive(:update_routine_sync).with(routine_fp, status: "pending").and_return(restored)

        post_with_csrf("/routines/#{routine_fp}/restore", {}, csrf: csrf, htmx: true)

        expect(last_response.status).to eq(200)
        expect(last_response.body).to include('data-term-key="term-2026-2"')
        expect(last_response.body).to include('data-term-sort-key="0|2026-04-20|2"')
      end

      it "carries data-year-groups on the skipped card returned by HTMX skip (#73)" do
        skipped = sample_routine.merge(status: "skipped")
        allow(deps[:repo]).to receive(:update_routine_sync).with(routine_fp, status: "skipped").and_return(skipped)

        post_with_csrf("/routines/#{routine_fp}/skip", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include('data-year-groups="Year 2"')
      end

      it "skips a routine via POST /routines/:fp/skip" do
        skipped = sample_routine.merge(status: "skipped")
        expect(deps[:repo]).to receive(:update_routine_sync).with(routine_fp, status: "skipped").and_return(skipped)

        post_with_csrf(
          "/routines/#{routine_fp}/skip",
          {},
          csrf: csrf,
          htmx: true
        )
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("notice-card-skipped")
        expect(last_response.body).to include("Undo")
      end

      it "restores a routine via POST /routines/:fp/restore" do
        restored = sample_routine.merge(status: "pending")
        expect(deps[:repo]).to receive(:update_routine_sync).with(routine_fp, status: "pending").and_return(restored)

        post_with_csrf(
          "/routines/#{routine_fp}/restore",
          {},
          csrf: csrf,
          htmx: true
        )
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Add to Calendar")
      end

      it "puts a routine that is still in the calendar back under Added" do
        deps[:repo].update_routine_sync(routine_fp, status: "skipped", sync_status: "synced", cal_event_id: "gcal-1")

        post_with_csrf("/routines/#{routine_fp}/restore", {}, csrf: csrf, htmx: true)
        expect(deps[:repo].get_routine(routine_fp)[:status]).to eq("synced")
      end

      it "asks for a routine to be added again when a newsletter moved it while it was skipped" do
        deps[:repo].update_routine_sync(routine_fp, status: "skipped", sync_status: "unsynced", cal_event_id: "gcal-1")

        post_with_csrf("/routines/#{routine_fp}/restore", {}, csrf: csrf, htmx: true)
        expect(deps[:repo].get_routine(routine_fp)[:status]).to eq("pending")
        expect(last_response.body).to include("Add to Calendar")
      end

      it "returns 404 when routine fingerprint does not exist" do
        post_with_csrf("/routines/#{"f" * 64}/skip", {}, csrf: csrf)
        expect(last_response.status).to eq(404)
      end

      %w[skip restore].each do |action|
        it "returns 404 when the routine vanishes before #{action} lands" do
          allow(deps[:repo]).to receive(:update_routine_sync)
            .and_raise(SchoolBell::Store::NotFoundError, "Routine #{routine_fp} not found")

          post_with_csrf("/routines/#{routine_fp}/#{action}", {}, csrf: csrf, htmx: true)
          expect(last_response.status).to eq(404)
          expect(last_response.body).to include("Routine not found")
        end
      end

      it "rejects POST /routines/:fp/skip without CSRF token with 403" do
        post "/routines/#{routine_fp}/skip", {}
        expect(last_response.status).to eq(403)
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
        expect(last_response.body).to include("Google Calendar")
      end

      it "maps a delete-race calendar-link error to 422" do
        allow(deps[:repo]).to receive(:delete_routine).with(routine_fp)
                                                      .and_raise(ArgumentError,
                                                                 "Cannot delete a routine linked to Google Calendar")
        post_with_csrf("/routines/#{routine_fp}/delete", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to include("Google Calendar")
      end

      it "maps a missing routine on delete to 404" do
        allow(deps[:repo]).to receive(:delete_routine).with(routine_fp)
                                                      .and_raise(SchoolBell::Store::NotFoundError)
        post_with_csrf("/routines/#{routine_fp}/delete", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(404)
      end

      it "deletes a routine via POST /routines/:fp/delete" do
        expect(deps[:repo]).to receive(:delete_routine).with(routine_fp)

        post_with_csrf("/routines/#{routine_fp}/delete", {}, csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/routines")
      end

      it "returns empty 200 when deleting a routine via HTMX" do
        expect(deps[:repo]).to receive(:delete_routine).with(routine_fp)

        post_with_csrf("/routines/#{routine_fp}/delete", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to eq("")
      end
    end
  end
end
