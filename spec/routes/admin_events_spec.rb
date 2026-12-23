# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/children_fixtures"

RSpec.describe "SchoolBell /events and /notices" do
  include_context "rack app with fake deps"
  include ChildrenFixtures

  it "redirects unauthenticated visitors from /events to /auth/login" do
    get "/events"
    expect(last_response.status).to eq(302)
    expect(last_response.headers["location"]).to end_with("/auth/login")
  end

  context "when authenticated" do
    before do
      sign_in_via_callback(mocks[:oauth])
    end

    let(:fp1) { "a" * 64 }
    let(:fp2) { "b" * 64 }
    let(:fp_non_htmx) { "c" * 64 }

    describe "GET /events" do
      it "shows For badges for matching children on notice cards" do
        deps[:repo].save_children(TEST_CHILDREN[0, 2].map(&:dup))
        seed_notice(title: "Assembly", start_date: "2099-06-10", year_groups: ["Year 3"])

        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("For Mia")
        expect(last_response.body).not_to include("For Jack")
      end

      it "shows For badges for all children on whole-school notices" do
        deps[:repo].save_children(TEST_CHILDREN[0, 2].map(&:dup))
        seed_notice(title: "Whole School Mass", start_date: "2099-06-10", year_groups: ["K-6"])

        get "/events"
        expect(last_response.body).to include("<title>Events · SchoolBell</title>")
        expect(last_response.body).to include("For Mia")
        expect(last_response.body).to include("For Jack")
      end

      it "renders primary and secondary newsletter source chips on event cards (BL-027)" do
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
        seed_notice(fp1, title: "Zoo Excursion", start_date: "2099-06-10",
                         newsletter_sha256: sha_a, newsletter_sha256s: [sha_a, sha_b])

        get "/events"
        body = last_response.body

        expect(body).to include(%(class="newsletter-sources"))
        expect(body).to include(%(class="newsletter-source-link is-primary"))
        expect(body).to include(%(href="/newsletters#nl-#{sha_a}"))
        expect(body).to include(%(title="Main source: Newsletter 12th October, Term 4 Week 1"))
        expect(body).to include("Term 4 Wk 1 · 12 Oct")
        expect(body).to include(%(class="newsletter-source-link is-secondary"))
        expect(body).to include(%(href="/newsletters#nl-#{sha_b}"))
        expect(body).to include("Also in:")
      end

      it "renders no source chip when the newsletter SHA is unknown (BL-027)" do
        seed_notice(fp1, title: "Orphan Event", start_date: "2099-06-10", newsletter_sha256: "f" * 64)

        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).not_to include("newsletter-source-link")
      end

      it "renders the compact primary source link on skipped event cards (BL-027)" do
        sha_a = "d" * 64
        deps[:repo].save_newsletter(sha_a, { status: "ok", newsletter_title: "Title A",
                                             newsletter_heading: "Newsletter 12th October, Term 4 Week 1",
                                             newsletter_heading_date: "2026-10-12",
                                             newsletter_date: "2026-10-12" })
        seed_notice(fp1, title: "Skipped Zoo", start_date: "2099-06-10", status: "skipped",
                         newsletter_sha256: sha_a)

        get "/events"
        expect(last_response.body).to include(%(class="skipped-source-link"))
        expect(last_response.body).to include(%(href="/newsletters#nl-#{sha_a}"))
      end

      it "confirms before permanently deleting a skipped notice (#75)" do
        seed_notice(status: "skipped")

        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include('hx-confirm="Permanently delete this skipped event?"')
      end

      it "offers merge for past and skipped events, with merge controls on skipped cards" do
        seed_notice(fp1, title: "Past Fete", start_date: (Date.today - 7).iso8601, status: "pending")
        seed_notice(fp2, title: "Skipped Fete", start_date: (Date.today + 7).iso8601, status: "skipped")

        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Select to merge")
        expect(last_response.body).not_to include('action="/notices/deduplicate"')
        expect(last_response.body).to include(%(data-merge-fp="#{fp2}"))
        expect(last_response.body).to include(%(data-merge-status="skipped"))
        expect(last_response.body).to include(%(data-merge-select value="#{fp2}"))
        expect(last_response.body).to include(%(data-merge-select value="#{fp1}"))
      end

      it "exposes source quotes for merge differentiation on normal and skipped cards" do
        seed_notice(fp1, title: "Parade", start_date: (Date.today + 7).iso8601, status: "pending",
                         source_quote: "Hall parade, gold coin donation")
        seed_notice(fp2, title: "Assembly", start_date: (Date.today + 7).iso8601, status: "skipped",
                         source_quote: "Year 3 only assembly")

        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include('data-merge-source-quote="Hall parade, gold coin donation"')
        expect(last_response.body).to include('data-merge-source-quote="Year 3 only assembly"')
      end

      it "does not offer merge when only one past or skipped event exists" do
        seed_notice(fp1, title: "Past Fete", start_date: (Date.today - 7).iso8601, status: "pending")

        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).not_to include("Select to merge")
      end

      it "does not offer merge when only one skipped event exists" do
        seed_notice(fp1, title: "Skipped Fete", start_date: (Date.today + 7).iso8601, status: "skipped")

        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).not_to include("Select to merge")
      end

      it "offers merge for two past skipped events via the past bucket alone" do
        seed_notice(fp1, title: "Past Skipped One", start_date: (Date.today - 7).iso8601, status: "skipped")
        seed_notice(fp2, title: "Past Skipped Two", start_date: (Date.today - 6).iso8601, status: "skipped")

        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Select to merge")
        expect(last_response.body).to include(%(data-merge-select value="#{fp1}"))
        expect(last_response.body).to include(%(data-merge-select value="#{fp2}"))
      end

      it "guards the merge-batch form against double-submit replay (#122)" do
        seed_notice
        seed_notice(fp2, title: "Cross Country", start_date: "2026-06-15")

        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include('hx-sync="this:drop"')
        expect(last_response.body).to include(%(hx-disabled-elt="find button[type='submit']"))
      end

      it "serves versioned brand and empty-state artwork (#135)" do
        deps[:repo].finish_guide("sub-parent-1") # the Getting started card replaces the empty state until then
        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to match(%r{/images/riso-bell\.jpg\?v=[0-9a-f]{12}})
        expect(last_response.body).to match(%r{/images/riso-empty\.jpg\?v=[0-9a-f]{12}})
        expect(last_response.body).not_to include('src="/images/riso-bell.jpg"')
      end

      it "renders the 5 status toolbar pills with Upcoming active by default" do
        seed_notice("fp-upcoming", status: "pending", start_date: "2099-06-10")
        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include('data-status-filter="upcoming" aria-pressed="true"')
        expect(last_response.body).to include('data-status-filter="pending" aria-pressed="false"')
        expect(last_response.body).to include('data-status-filter="approved" aria-pressed="false"')
        expect(last_response.body).to include('data-status-filter="skipped" aria-pressed="false"')
        expect(last_response.body).to include('data-status-filter="past" aria-pressed="false"')
        expect(last_response.body).to include('data-hide-past-skipped aria-pressed="false" hidden')
        expect(last_response.body).to include("Show upcoming events")
      end

      it "renders the Updated in newsletter badge only for approved notices with details_updated" do
        seed_notice(fp1, status: "approved", sync_status: "synced", details_updated: true)
        seed_notice(fp2, title: "Pending Update", status: "pending", details_updated: true)

        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body.scan("Updated in newsletter").size).to eq(1)
      end

      it "renders a possible duplicate alert with Merge into existing HTMX button" do
        seed_notice(fp1, title: "Athletics Day", status: "pending",
                         possible_duplicate_of: fp2, possible_duplicate_title: "Sports Carnival")

        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Possible duplicate of Sports Carnival")
        expect(last_response.body).to include("Merge into existing")
        expect(last_response.body).to include("hx-post=\"/notices/#{fp1}/merge\"")
        expect(last_response.body).to include('hx-target="#notice-list"')
        expect(last_response.body).to include('hx-swap="outerHTML"')
        expect(last_response.body).to include('hx-disabled-elt="this"')
      end

      it "shows a no-duplicates message when dedup sweep finds nothing" do
        get "/events?dedup_merged=0&dedup_routines=0&dedup_flagged=0"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("No duplicate events found.")
      end

      it "shows merged and routine-overlap counts when dedup sweep finds duplicates" do
        get "/events?dedup_merged=1&dedup_routines=2&dedup_flagged=abc"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Merged 1 duplicate event")
        expect(last_response.body).to include("2 routine overlaps skipped")
      end
    end

    describe "POST /notices/:fp/edit" do
      it "edits mutable fields via HTMX without allowing status mass-assignment" do
        seed_notice

        post_with_csrf(
          "/notices/#{fp1}/edit",
          { "title" => "P&C AGM", "start_date" => "2026-06-10", "all_day" => "1", "status" => "approved" },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("P&amp;C AGM")
        expect(deps[:repo].get_notice(fp1)[:status]).to eq("pending")
      end

      it "redirects on non-HTMX notice edit" do
        seed_notice(fp_non_htmx, title: "Assembly", start_date: "2026-06-12")

        post_with_csrf(
          "/notices/#{fp_non_htmx}/edit",
          { "title" => "School Assembly", "start_date" => "2026-06-12", "all_day" => "1" },
          csrf: csrf
        )
        expect(last_response.status).to eq(302)
      end

      it "does not fetch newsletters on a non-HTMX notice edit redirect (BL-027 code review)" do
        seed_notice(fp_non_htmx, title: "Assembly", start_date: "2026-06-12", newsletter_sha256: "d" * 64)
        token = csrf # evaluate now: fetching the token GETs /events, which legitimately lists newsletters
        expect(deps[:repo]).not_to receive(:list_newsletters)

        post_with_csrf(
          "/notices/#{fp_non_htmx}/edit",
          { "title" => "School Assembly", "start_date" => "2026-06-12", "all_day" => "1" },
          csrf: token
        )
        expect(last_response.status).to eq(302)
      end

      it "strips HTML tags and clears invalid dates/times on notice edit" do
        seed_notice

        post_with_csrf(
          "/notices/#{fp1}/edit",
          {
            "title" => "<b>P&C</b> AGM\u0000",
            "start_date" => "not-a-date",
            "end_date" => "2026-99-99",
            "start_time" => "25:99",
            "end_time" => "",
            "location" => "<script>x</script>Hall",
            "year_groups" => "Year 1, <b>Year 2</b>",
            "deadline" => "bad-date"
          },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(200)
        updated = deps[:repo].get_notice(fp1)
        expect(updated[:title]).to eq("P&C AGM")
        expect(updated[:start_date]).to eq("")
        expect(updated[:end_date]).to be_nil
        expect(updated[:start_time]).to be_nil
        expect(updated[:deadline]).to be_nil
        expect(updated[:year_groups]).to eq(["Year 1", "Year 2"])
      end

      it "returns 404 when the notice vanishes before an edit-save lands" do
        seed_notice

        allow(deps[:repo]).to receive(:update_notice_fields)
          .and_raise(SchoolBell::Store::NotFoundError, "Notice #{fp1} not found")

        post_with_csrf("/notices/#{fp1}/edit", { "title" => "New Title" }, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(404)
        expect(last_response.body).to include("Notice not found")
      end
    end

    describe "POST /notices/:fp/approve" do
      def stub_refresh_error(error_class, message)
        allow(mocks[:oauth]).to receive(:refresh_access_token).and_raise(error_class, message)
      end

      def stub_sync_error(error)
        allow(mocks[:sync_service]).to receive(:sync_event).and_raise(error)
      end

      it "passes matching_children to the calendar sync service on approve" do
        deps[:repo].save_children(TEST_CHILDREN[0, 2].map(&:dup))
        seed_notice(year_groups: ["Year 3"])
        stub_refresh_access_token(mocks[:oauth])
        expect(mocks[:sync_service]).to receive(:sync_event) do |payload|
          expect(payload[:matching_children]).to eq([TEST_CHILDREN[0]])
          { sync_status: "synced", cal_event_id: "gcal-1" }
        end

        post_with_csrf("/notices/#{fp1}/approve", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
      end

      it "approves a notice and syncs it to Google Calendar" do
        seed_notice
        stub_refresh_access_token(mocks[:oauth])
        expect(mocks[:sync_service]).to receive(:sync_event)
          .and_return(sync_status: "synced", cal_event_id: "gcal-1")

        post_with_csrf("/notices/#{fp1}/approve", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(deps[:repo].get_notice(fp1)[:cal_event_id]).to eq("gcal-1")
      end

      it "marks a notice detached when Google Calendar returns 404 on approve" do
        seed_notice(status: "approved", sync_status: "synced", cal_event_id: "gcal-1")
        stub_refresh_access_token(mocks[:oauth])
        expect(mocks[:sync_service]).to receive(:sync_event)
          .and_return(sync_status: "detached", cal_event_id: "gcal-1")

        post_with_csrf("/notices/#{fp1}/approve", csrf: csrf, htmx: true)
        expect(last_response.body).to include("Add back to Calendar")
      end

      it "inserts a new calendar event when approving a detached notice via the primary approve action" do
        seed_notice(status: "approved", sync_status: "detached", cal_event_id: "gcal-1")
        stub_refresh_access_token(mocks[:oauth])
        expect(mocks[:sync_service]).to receive(:sync_event) do |payload|
          expect(payload[:cal_event_id]).to be_nil
          { sync_status: "synced", cal_event_id: "gcal-2" }
        end

        post_with_csrf("/notices/#{fp1}/approve", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(deps[:repo].get_notice(fp1)[:cal_event_id]).to eq("gcal-2")
      end

      [
        { description: "returns 401 reconnect prompt when Google OAuth raises InvalidGrantError",
          error: [SchoolBell::Auth::InvalidGrantError, "revoked"], status: 401,
          includes: ["Reconnect Google Calendar"], excludes: [] },
        { description: "returns 502 for base OAuthError during calendar sync instead of 500 (#126)",
          error: [SchoolBell::Auth::OAuthError, "token endpoint timed out"], status: 502,
          includes: ["Could not sync to Google Calendar. Please try again."],
          excludes: ["Reconnect Google Calendar", "/auth/login?reconsent=1"] },
        { description: "returns 401 reconnect for token DecryptionError during calendar sync instead of 500",
          error: [SchoolBell::Auth::DecryptionError, "bad token payload"], status: 401,
          includes: ["Reconnect Google Calendar"], excludes: [] }
      ].each do |row|
        it row[:description] do
          seed_notice
          stub_refresh_error(*row[:error])

          post_with_csrf("/notices/#{fp1}/approve", csrf: csrf, htmx: true)
          expect(last_response.status).to eq(row[:status])
          row[:includes].each { |fragment| expect(last_response.body).to include(fragment) }
          row[:excludes].each { |fragment| expect(last_response.body).not_to include(fragment) }
        end
      end

      it "returns 422 when approving a notice with a blank start_date" do
        seed_notice(fp1, start_date: "")
        stub_refresh_access_token(mocks[:oauth])
        allow(mocks[:sync_service]).to receive(:sync_event)
          .and_raise(SchoolBell::Calendar::InvalidEventError, "start_date is required")

        post_with_csrf("/notices/#{fp1}/approve", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to include("start_date is required")
      end

      [
        { description: "returns 502 with a friendly message when Google Calendar raises SyncError",
          error: -> { SchoolBell::Calendar::SyncError.new("network timeout") }, status: 502,
          includes: ["Could not sync to Google Calendar. Please try again."], check_logger: false },
        { description: "returns 401 reconnect when SyncError carries a 401 status_code",
          error: lambda {
            SchoolBell::Calendar::SyncError.new("Calendar sync failed: SchoolBell::Calendar::CalendarClient::Error",
                                                status_code: 401)
          },
          status: 401, includes: ["Reconnect Google Calendar"], check_logger: true },
        { description: "returns 422 asking to check the event details when SyncError carries a 400 status_code",
          error: lambda {
            SchoolBell::Calendar::SyncError.new("Calendar sync failed: SchoolBell::Calendar::CalendarClient::Error",
                                                status_code: 400)
          },
          status: 422, includes: ["Google Calendar rejected this event", "check its details"], check_logger: false },
        { description: "returns 502 when SyncError carries any other status_code",
          error: lambda {
            SchoolBell::Calendar::SyncError.new("Calendar sync failed: SchoolBell::Calendar::CalendarClient::Error",
                                                status_code: 429)
          },
          status: 502, includes: ["Could not sync to Google Calendar. Please try again."], check_logger: false }
      ].each do |row|
        it row[:description] do
          seed_notice(fp1)
          stub_refresh_access_token(mocks[:oauth])
          stub_sync_error(row[:error].call)
          allow(deps[:logger]).to receive(:warn) if row[:check_logger]

          post_with_csrf("/notices/#{fp1}/approve", csrf: csrf, htmx: true)
          expect(last_response.status).to eq(row[:status])
          row[:includes].each { |fragment| expect(last_response.body).to include(fragment) }
          next unless row[:check_logger]

          expect(deps[:logger]).to have_received(:warn)
            .with(hash_including(event: "calendar_sync_failed", status_code: 401))
        end
      end
    end

    describe "POST /notices/:fp/recreate" do
      it "recreates a detached notice with cal_event_id cleared" do
        seed_notice(status: "approved", sync_status: "detached", cal_event_id: "gcal-1")
        stub_refresh_access_token(mocks[:oauth])
        expect(mocks[:sync_service]).to receive(:sync_event) do |payload|
          expect(payload[:cal_event_id]).to be_nil
          { sync_status: "synced", cal_event_id: "gcal-2" }
        end

        post_with_csrf("/notices/#{fp1}/recreate", csrf: csrf, htmx: true)
        expect(deps[:repo].get_notice(fp1)[:cal_event_id]).to eq("gcal-2")
      end

      it "rejects recreating a notice that is not detached (replayed POST) with 409" do
        seed_notice(status: "approved", sync_status: "synced", cal_event_id: "gcal-2")
        expect(mocks[:sync_service]).not_to receive(:sync_event)

        post_with_csrf("/notices/#{fp1}/recreate", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(409)
        expect(last_response.body).to include("not detached")
      end
    end

    describe "calendar sync persistence failures" do
      def expect_sync_persist_failure_log(fingerprint:, cal_event_id:)
        expect(deps[:logger]).to have_received(:error).with(hash_including(
                                                              event: "calendar_sync_persist_failed",
                                                              fingerprint: fingerprint,
                                                              cal_event_id: cal_event_id,
                                                              error_class: "RuntimeError"
                                                            ))
      end

      [
        { description: "returns 404 when the notice vanishes before an approved sync is persisted",
          action: "approve", seed_overrides: {}, cal_event_id: "gcal-1" },
        { description: "returns 404 when the notice vanishes before a recreated sync is persisted",
          action: "recreate",
          seed_overrides: { status: "approved", sync_status: "detached", cal_event_id: "gcal-1" },
          cal_event_id: "gcal-2" }
      ].each do |row|
        it row[:description] do
          seed_notice(**row[:seed_overrides])
          stub_refresh_access_token(mocks[:oauth])
          allow(mocks[:sync_service]).to receive(:sync_event)
            .and_return(sync_status: "synced", cal_event_id: row[:cal_event_id])
          allow(deps[:repo]).to receive(:update_notice_sync)
            .and_raise(SchoolBell::Store::NotFoundError, "Notice #{fp1} not found")

          post_with_csrf("/notices/#{fp1}/#{row[:action]}", csrf: csrf, htmx: true)
          expect(last_response.status).to eq(404)
          expect(last_response.body).to include("Notice not found")
        end
      end

      [
        { description: "logs the fingerprint and returned cal_event_id when persisting an approved sync fails",
          action: "approve", seed_overrides: {}, cal_event_id: "gcal-orphan" },
        { description: "logs the fingerprint and returned cal_event_id when persisting a recreated sync fails",
          action: "recreate",
          seed_overrides: { status: "approved", sync_status: "detached", cal_event_id: "gcal-1" },
          cal_event_id: "gcal-orphan-2" }
      ].each do |row|
        it row[:description] do
          seed_notice(**row[:seed_overrides])
          stub_refresh_access_token(mocks[:oauth])
          allow(mocks[:sync_service]).to receive(:sync_event)
            .and_return(sync_status: "synced", cal_event_id: row[:cal_event_id])
          allow(deps[:repo]).to receive(:update_notice_sync).and_raise(RuntimeError, "firestore unavailable")
          allow(deps[:logger]).to receive(:error)

          post_with_csrf("/notices/#{fp1}/#{row[:action]}", csrf: csrf, htmx: true)
          expect(last_response.status).to eq(500)
          expect_sync_persist_failure_log(fingerprint: fp1, cal_event_id: row[:cal_event_id])
        end
      end
    end

    describe "POST /notices/:fp/skip and restore" do
      it "skips a notice via non-HTMX redirect and restores it via HTMX" do
        seed_notice

        post_with_csrf("/notices/#{fp1}/skip", csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(deps[:repo].get_notice(fp1)[:status]).to eq("skipped")

        post_with_csrf("/notices/#{fp1}/restore", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(deps[:repo].get_notice(fp1)[:status]).to eq("pending")
      end

      it "preserves the compact source link on HTMX skip and the chip on HTMX restore (BL-027)" do
        sha_a = "d" * 64
        deps[:repo].save_newsletter(sha_a, { status: "ok", newsletter_title: "Title A",
                                             newsletter_heading: "Newsletter 12th October, Term 4 Week 1",
                                             newsletter_heading_date: "2026-10-12",
                                             newsletter_date: "2026-10-12" })
        seed_notice(fp1, title: "Zoo Excursion", start_date: "2099-06-10", newsletter_sha256: sha_a)

        post_with_csrf("/notices/#{fp1}/skip", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include(%(class="skipped-source-link"))
        expect(last_response.body).to include(%(href="/newsletters#nl-#{sha_a}"))

        post_with_csrf("/notices/#{fp1}/restore", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include(%(class="newsletter-source-link is-primary"))
      end

      [
        { description: "returns 404 when skipping an unknown notice", fingerprint: "does-not-exist" },
        { description: "returns 404 when skipping a valid-format but missing notice", fingerprint: "f" * 64 }
      ].each do |row|
        it row[:description] do
          post_with_csrf("/notices/#{row[:fingerprint]}/skip", csrf: csrf)
          expect(last_response.status).to eq(404)
        end
      end

      %w[skip restore].each do |action|
        it "returns 404 when the notice vanishes before #{action} lands" do
          seed_notice
          allow(deps[:repo]).to receive(:update_notice_sync)
            .and_raise(SchoolBell::Store::NotFoundError, "Notice #{fp1} not found")

          post_with_csrf("/notices/#{fp1}/#{action}", csrf: csrf, htmx: true)
          expect(last_response.status).to eq(404)
          expect(last_response.body).to include("Notice not found")
        end
      end
    end

    describe "POST /notices/skip_remaining" do
      let(:future_date) { (Date.today + 7).iso8601 }

      it "preserves newsletter chips through the HTMX list funnel (BL-027 code review)" do
        sha_a = "d" * 64
        deps[:repo].save_newsletter(sha_a, { status: "ok", newsletter_title: "Title A",
                                             newsletter_heading: "Newsletter 12th October, Term 4 Week 1",
                                             newsletter_heading_date: "2026-10-12",
                                             newsletter_date: "2026-10-12" })
        seed_notice(fp1, start_date: future_date, status: "pending", newsletter_sha256: sha_a)

        post_with_csrf("/notices/skip_remaining", {}, csrf: csrf, htmx: true)

        expect(last_response.status).to eq(200)
        expect(last_response.body).to include(%(class="skipped-source-link"))
        expect(last_response.body).to include(%(href="/newsletters#nl-#{sha_a}"))
      end

      it "bulk skips only remaining non-past pending notices" do
        seed_notice(fp1, start_date: future_date, status: "pending", sync_status: "unsynced")
        seed_notice(fp2, title: "Cross Country", start_date: future_date,
                         status: "approved", sync_status: "synced")

        post_with_csrf("/notices/skip_remaining", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(deps[:repo].get_notice(fp1)[:status]).to eq("skipped")
        expect(deps[:repo].get_notice(fp2)[:status]).to eq("approved")
      end

      it "does not skip past or other-year pending notices unless all=1 is passed" do
        deps[:repo].save_default_year_groups(["Year 3"])
        past_fp = "3" * 64
        other_fp = "4" * 64
        seed_notice(fp1, start_date: future_date, year_groups: ["Year 3"], status: "pending")
        seed_notice(past_fp, title: "Old", start_date: (Date.today - 7).iso8601, year_groups: ["Year 3"],
                             status: "pending")
        seed_notice(other_fp, title: "Other", start_date: future_date, year_groups: ["Year 6"], status: "pending")

        post_with_csrf("/notices/skip_remaining", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(deps[:repo].get_notice(fp1)[:status]).to eq("skipped")
        expect(deps[:repo].get_notice(past_fp)[:status]).to eq("pending")
        expect(deps[:repo].get_notice(other_fp)[:status]).to eq("pending")

        post_with_csrf("/notices/skip_remaining?all=1", csrf: csrf, htmx: true)
        expect(deps[:repo].get_notice(other_fp)[:status]).to eq("skipped")
        expect(deps[:repo].get_notice(past_fp)[:status]).to eq("pending")
      end

      it "does not clobber a notice approved after the skip_remaining snapshot" do
        seed_notice(fp1, start_date: future_date, status: "pending", sync_status: "unsynced")
        seed_notice(fp2, title: "Cross Country", start_date: future_date,
                         status: "pending", sync_status: "unsynced")
        allow(deps[:repo]).to receive(:bulk_update_notice_sync).and_wrap_original do |original, fps, **kwargs|
          deps[:repo].update_notice_sync(fp1, status: "approved", cal_event_id: "gcal-1", sync_status: "synced")
          original.call(fps, **kwargs)
        end

        post_with_csrf("/notices/skip_remaining", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(deps[:repo].get_notice(fp1)[:status]).to eq("approved")
        expect(deps[:repo].get_notice(fp1)[:cal_event_id]).to eq("gcal-1")
        expect(deps[:repo].get_notice(fp2)[:status]).to eq("skipped")
      end

      it "bulk skips many pending notices via batched writes instead of per-notice update_sync calls" do
        20.times do |i|
          seed_notice(format("%064x", i + 1), title: "Pending #{i}", start_date: future_date, status: "pending")
        end
        expect(deps[:repo]).not_to receive(:update_notice_sync)

        post_with_csrf("/notices/skip_remaining", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(deps[:repo].list_notices.count { |n| n[:status] == "skipped" }).to eq(20)
      end

      it "handles skip_remaining with no pending notices and non-HTMX redirect" do
        seed_notice(fp1, title: "Approved", start_date: future_date, status: "approved")

        post_with_csrf("/notices/skip_remaining", csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(deps[:repo].get_notice(fp1)[:status]).to eq("approved")
      end
    end

    describe "actions on a merged notice" do
      it "returns 404 and cannot resurrect actions on a merged notice" do
        seed_notice(fp1, title: "Merged Duplicate", status: "merged", merged_into: fp2)
        stub_refresh_access_token(mocks[:oauth])

        %w[skip restore approve recreate convert_to_routine].each do |action|
          post_with_csrf("/notices/#{fp1}/#{action}", csrf: csrf, htmx: true)
          expect(last_response.status).to eq(404), "expected 404 for #{action}, got #{last_response.status}"
        end
        expect(deps[:repo].get_notice(fp1)[:status]).to eq("merged")
        expect(deps[:repo].list_notices.map { |n| n[:fingerprint] }).not_to include(fp1)
      end
    end

    describe "POST /notices/:fp/merge" do
      it "merges a possible duplicate notice into its target via HTMX" do
        seed_notice(fp1, title: "Athletics Day", status: "pending",
                         possible_duplicate_of: fp2, possible_duplicate_title: "Sports Carnival")
        seed_notice(fp2, title: "Sports Carnival", status: "approved", sync_status: "synced")
        expect(deps[:repo]).to receive(:merge_notice_into).with(fp1, fp2).and_return(deps[:repo].get_notice(fp2))

        post_with_csrf("/notices/#{fp1}/merge", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include('id="notice-list"')
        expect(last_response.body).to include('role="status"')
        expect(last_response.body).to include('aria-live="polite"')
        expect(last_response.body).to include("Merged duplicate into Sports Carnival.")
      end

      it "redirects to /events on non-HTMX notice merge" do
        seed_notice(fp1, title: "Athletics Day", status: "pending",
                         possible_duplicate_of: fp2, possible_duplicate_title: "Sports Carnival")
        expect(deps[:repo]).to receive(:merge_notice_into).with(fp1, fp2).and_return(nil)

        post_with_csrf("/notices/#{fp1}/merge", csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/events")
      end

      it "returns 422 when merging a notice without a valid possible_duplicate_of target" do
        seed_notice(fp1, status: "pending")

        post_with_csrf("/notices/#{fp1}/merge", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to include("No merge target")
      end

      it "returns 422 with a clear message when merging an approved source into a pending target" do
        seed_notice(fp1, title: "Approved Event", status: "approved", sync_status: "synced",
                         cal_event_id: "gcal-1", possible_duplicate_of: fp2, possible_duplicate_title: "Pending")
        seed_notice(fp2, title: "Pending Event", status: "pending")

        post_with_csrf("/notices/#{fp1}/merge", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to include("Google Calendar")
        expect(deps[:repo].get_notice(fp1)[:status]).to eq("approved")
      end

      it "returns 422 for a merge cycle instead of 500" do
        seed_notice(fp1, title: "Cycle 1", status: "pending", possible_duplicate_of: fp2)
        seed_notice(fp2, title: "Cycle 2", status: "merged", merged_into: fp1)

        post_with_csrf("/notices/#{fp1}/merge", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to include("cycle")
      end

      it "returns 404 when merging into a target notice that does not exist" do
        seed_notice(fp1, status: "pending", possible_duplicate_of: fp2)
        allow(deps[:repo]).to receive(:merge_notice_into)
          .with(fp1, fp2)
          .and_raise(SchoolBell::Store::NotFoundError, "missing target")

        post_with_csrf("/notices/#{fp1}/merge", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(404)
        expect(last_response.body).to include("missing target")
      end
    end

    describe "POST /notices/:fp/convert_to_routine" do
      it "renders Looks like a routine badge and converts a flagged notice to a routine" do
        seed_notice(fp1, title: "Library Day", start_date: "2026-11-11",
                         year_groups: ["Year 2"], status: "pending", likely_routine: true)

        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Looks like a routine")
        expect(last_response.body).to include("Convert to Routine")
        expect(last_response.body).to include("hx-post=\"/notices/#{fp1}/convert_to_routine\"")

        post_with_csrf("/notices/#{fp1}/convert_to_routine", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(deps[:repo].get_notice(fp1)[:status]).to eq("skipped")

        routines = deps[:repo].list_routines
        expect(routines.size).to eq(1)
        expect(routines.first[:title]).to eq("Library Day")
        expect(routines.first[:days_of_week]).to eq(["WE"])
        expect(routines.first[:year_groups]).to eq(["Year 2"])
      end

      it "carries newsletter_sha256s provenance onto the converted routine (BL-027 code review)" do
        sha_a = "d" * 64
        sha_b = "e" * 64
        seed_notice(fp1, title: "Library Day", start_date: "2026-11-11",
                         year_groups: ["Year 2"], status: "pending", likely_routine: true,
                         newsletter_sha256: sha_a, newsletter_sha256s: [sha_a, sha_b])

        post_with_csrf("/notices/#{fp1}/convert_to_routine", {}, csrf: csrf, htmx: true)

        expect(last_response.status).to eq(200)
        routine = deps[:repo].list_routines.first
        expect(routine[:newsletter_sha256]).to eq(sha_a)
        expect(routine[:newsletter_sha256s]).to eq([sha_a, sha_b])
      end

      it "redirects to /routines on non-HTMX convert_to_routine" do
        seed_notice(fp1, title: "Library Day", start_date: "2026-11-11", status: "pending", likely_routine: true)
        post_with_csrf("/notices/#{fp1}/convert_to_routine", csrf: csrf, htmx: false)
        expect(last_response.status).to eq(302)
        expect(last_response.location).to end_with("/routines")
      end

      it "returns 422 on weekend/invalid start_date convert_to_routine" do
        seed_notice(fp2, title: "Weekend Fair", start_date: "2026-11-14", status: "pending", likely_routine: true)
        post_with_csrf("/notices/#{fp2}/convert_to_routine", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
      end

      it "refuses to convert a synced notice to a routine and hides its Convert button" do
        seed_notice(fp1, title: "Library Day", start_date: "2026-11-11", status: "approved",
                         sync_status: "synced", cal_event_id: "gcal-1", likely_routine: true)

        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).not_to include("hx-post=\"/notices/#{fp1}/convert_to_routine\"")

        expect(deps[:repo]).not_to receive(:upsert_routine)
        post_with_csrf("/notices/#{fp1}/convert_to_routine", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to include("Google Calendar")
        expect(deps[:repo].get_notice(fp1)[:status]).to eq("approved")
        expect(deps[:repo].list_routines).to be_empty
      end

      it "returns 404 and keeps the converted routine when skipping the source notice finds it gone" do
        seed_notice(fp1, title: "Library Day", start_date: "2026-11-11", status: "pending", likely_routine: true)
        allow(deps[:repo]).to receive(:update_notice_sync)
          .and_raise(SchoolBell::Store::NotFoundError, "Notice #{fp1} not found")
        allow(deps[:logger]).to receive(:warn)

        post_with_csrf("/notices/#{fp1}/convert_to_routine", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(404)
        expect(last_response.body).to include("Notice not found")
        expect(deps[:logger]).to have_received(:warn).with(hash_including(
                                                             event: "convert_to_routine_notice_not_found",
                                                             fingerprint: fp1
                                                           ))
        expect(deps[:repo].list_routines.size).to eq(1)
        expect(deps[:repo].get_notice(fp1)[:status]).to eq("pending")
      end

      it "returns 500 when skipping the source notice fails transiently after the routine is saved" do
        seed_notice(fp1, title: "Library Day", start_date: "2026-11-11", status: "pending", likely_routine: true)
        allow(deps[:repo]).to receive(:update_notice_sync).and_raise(RuntimeError, "firestore unavailable")

        post_with_csrf("/notices/#{fp1}/convert_to_routine", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(500)
        expect(deps[:repo].list_routines.size).to eq(1)
        expect(deps[:repo].get_notice(fp1)[:status]).to eq("pending")
      end
    end

    describe "POST /notices/deduplicate" do
      it "runs POST /notices/deduplicate and renders a summary banner on /events" do
        future = (Date.today + 7).iso8601
        seed_notice(fp1, title: "Book Week Parade", start_date: future, status: "pending")
        seed_notice(fp2, title: "Book Week Parade Reminder", start_date: future, status: "pending")
        allow(deps[:notice_deduplicator]).to receive(:run)
          .and_return({ merged: 2, routine_overlaps: 1, flagged: 1 })

        get "/events"
        expect(last_response.body).to include('action="/notices/deduplicate"')
        expect(last_response.body).to include("Clean up duplicates")

        post_with_csrf("/notices/deduplicate", csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(last_response.location).to include("/events?dedup_merged=2&dedup_routines=1&dedup_flagged=1")

        get "/events?dedup_merged=2&dedup_routines=1&dedup_flagged=1"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Merged 2 duplicate events")
        expect(last_response.body).to include("1 routine overlap skipped")
        expect(last_response.body).to include("1 flagged to review")
      end

      it "passes a monotonic 50-second deadline to the dedup sweep" do
        expect(deps[:notice_deduplicator]).to receive(:run) do |deadline:|
          expect(deadline).to be_within(5).of(Process.clock_gettime(Process::CLOCK_MONOTONIC) + 50)
          { merged: 0, routine_overlaps: 0, flagged: 0 }
        end

        post_with_csrf("/notices/deduplicate", csrf: csrf)
        expect(last_response.status).to eq(302)
      end

      it "returns 422 with a logged warning when the dedup sweep raises ArgumentError" do
        allow(deps[:notice_deduplicator]).to receive(:run)
          .and_raise(ArgumentError, "Cannot merge an event linked to Google Calendar")
        expect(deps[:logger]).to receive(:warn).with(hash_including(event: "dedup_sweep_rejected"))

        post_with_csrf("/notices/deduplicate", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to include("Google Calendar")
      end
    end

    describe "POST /notices/merge_batch" do
      let(:fp3) { "d" * 64 }

      it "merges selected notices into target via HTMX and sanitizes field overrides" do
        seed_notice(fp1, title: "Athletics Day", status: "pending")
        seed_notice(fp2, title: "Sports Carnival", status: "pending")
        seed_notice(fp3, title: "Athletics Carnival", status: "pending")

        post_with_csrf(
          "/notices/merge_batch",
          {
            "target_fingerprint" => fp1,
            "source_fingerprints" => [fp2, fp3, fp1, fp2],
            "title" => "<b>Sports Carnival</b>",
            "location" => "Oval"
          },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include('id="notice-list"')
        expect(last_response.body).to include('role="status"')
        expect(last_response.body).to include("Merged 2 events into Sports Carnival.")
        merged = deps[:repo].get_notice(fp1)
        expect(merged[:title]).to eq("Sports Carnival")
        expect(merged[:location]).to eq("Oval")
        expect(deps[:repo].get_notice(fp2)[:status]).to eq("merged")
        expect(deps[:repo].get_notice(fp3)[:status]).to eq("merged")
      end

      it "merges a skipped source into a past pending target" do
        seed_notice(fp1, title: "Past Fete", start_date: (Date.today - 7).iso8601, status: "pending")
        seed_notice(fp2, title: "Skipped Fete Copy", start_date: (Date.today - 7).iso8601, status: "skipped")

        post_with_csrf(
          "/notices/merge_batch",
          { "target_fingerprint" => fp1, "source_fingerprints" => [fp2] },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Merged 1 event into Past Fete.")
        expect(deps[:repo].get_notice(fp2)[:status]).to eq("merged")
        expect(deps[:repo].get_notice(fp2)[:merged_into]).to eq(fp1)
        expect(deps[:repo].get_notice(fp1)[:status]).to eq("pending")
      end

      it "redirects to /events on non-HTMX batch merge" do
        seed_notice(fp1, title: "Athletics Day", status: "pending")
        seed_notice(fp2, title: "Sports Carnival", status: "pending")

        post_with_csrf(
          "/notices/merge_batch",
          { "target_fingerprint" => fp1, "source_fingerprints" => [fp2] },
          csrf: csrf
        )
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/events")
        expect(deps[:repo].get_notice(fp2)[:status]).to eq("merged")
      end

      it "reports the missing source notice accurately without merging earlier sources" do
        seed_notice(fp1, title: "Target", status: "pending")
        seed_notice(fp2, title: "Source A", status: "pending")
        missing = "e" * 64

        post_with_csrf(
          "/notices/merge_batch",
          { "target_fingerprint" => fp1, "source_fingerprints" => [fp2, missing] },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(404)
        expect(last_response.body).to include("Source notice #{missing} not found")
        expect(deps[:repo].get_notice(fp2)[:status]).to eq("pending")
      end

      it "returns 422 for invalid target_fingerprint" do
        post_with_csrf(
          "/notices/merge_batch",
          { "target_fingerprint" => "bad-id", "source_fingerprints" => [fp2] },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(422)
      end

      it "returns 422 for empty source_fingerprints" do
        post_with_csrf(
          "/notices/merge_batch",
          { "target_fingerprint" => fp1, "source_fingerprints" => [fp1] },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(422)
      end

      it "returns 422 for ArgumentError cycle/approved-source errors instead of 500" do
        seed_notice(fp1, title: "Target", status: "pending")
        seed_notice(fp2, title: "Approved Source", status: "approved", sync_status: "synced", cal_event_id: "gcal-1")

        post_with_csrf("/notices/merge_batch",
                       { "target_fingerprint" => fp1, "source_fingerprints" => [fp2] },
                       csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to include("Google Calendar")
      end

      it "returns 422 when more than 10 source fingerprints are provided" do
        too_many = (1..11).map { |i| format("%064x", i) }
        post_with_csrf(
          "/notices/merge_batch",
          { "target_fingerprint" => fp1, "source_fingerprints" => too_many },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(422)
      end
    end

    describe "POST /notices/:fp/delete" do
      it "deletes a skipped notice via HTMX and returns an empty body" do
        seed_notice(fp1, title: "Old Assembly", status: "skipped")
        expect(deps[:repo]).to receive(:delete_notice).with(fp1)

        post_with_csrf("/notices/#{fp1}/delete", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to eq("")
      end

      it "refuses to delete a skipped notice still linked to Google Calendar" do
        seed_notice(fp1, title: "Synced Assembly", status: "skipped", sync_status: "synced",
                         cal_event_id: "gcal-1")
        expect(deps[:repo]).not_to receive(:delete_notice)

        post_with_csrf("/notices/#{fp1}/delete", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to include("Google Calendar")
        expect(deps[:repo].get_notice(fp1)).not_to be_nil
      end

      it "hides Delete for skipped notices still linked to Google Calendar" do
        seed_notice(fp1, title: "Synced Assembly", status: "skipped", sync_status: "synced",
                         cal_event_id: "gcal-1")
        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).not_to include("hx-post=\"/notices/#{fp1}/delete\"")
      end

      it "redirects to /events on non-HTMX delete of a skipped notice" do
        seed_notice(fp1, title: "Old Assembly", status: "skipped")
        expect(deps[:repo]).to receive(:delete_notice).with(fp1)

        post_with_csrf("/notices/#{fp1}/delete", csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/events")
      end

      it "returns 422 when the notice changes before delete lands" do
        seed_notice(fp1, title: "Old Assembly", status: "skipped")
        allow(deps[:repo]).to receive(:delete_notice).with(fp1)
                                                     .and_raise(ArgumentError, "Only skipped notices can be deleted")

        post_with_csrf("/notices/#{fp1}/delete", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to include("Only skipped notices can be deleted")
      end

      it "returns 404 when the notice vanishes before delete lands" do
        seed_notice(fp1, title: "Old Assembly", status: "skipped")
        allow(deps[:repo]).to receive(:delete_notice).with(fp1)
                                                     .and_raise(SchoolBell::Store::NotFoundError, "gone")

        post_with_csrf("/notices/#{fp1}/delete", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(404)
        expect(last_response.body).to include("Notice not found")
      end

      it "returns 422 when deleting a notice that is not skipped" do
        seed_notice(fp1, title: "Active Event", status: "pending")

        post_with_csrf("/notices/#{fp1}/delete", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
      end
    end

    describe "POST /notices/clear_skipped" do
      it "shows a no-op message when there are no skipped notices" do
        post_with_csrf("/notices/clear_skipped", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("No skipped events to clear.")
      end

      it "deletes all skipped notices via HTMX and returns updated _notice_list" do
        seed_notice(fp1, title: "Old Assembly", status: "skipped")
        expect(deps[:repo]).to receive(:delete_skipped_notices).and_return(1)

        post_with_csrf("/notices/clear_skipped", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include('id="notice-list"')
        expect(last_response.body).to include('role="status"')
        expect(last_response.body).to include("Cleared 1 skipped event.")
      end

      it "mentions calendar-linked skipped events were kept when some remain" do
        future = (Date.today + 7).iso8601
        seed_notice(fp1, title: "Synced Assembly", start_date: future, status: "skipped",
                         sync_status: "synced", cal_event_id: "gcal-1")
        seed_notice(fp2, title: "Plain Skip", start_date: future, status: "skipped")

        post_with_csrf("/notices/clear_skipped", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Cleared 1 skipped event.")
        expect(last_response.body).to include("kept")
        expect(deps[:repo].get_notice(fp1)).not_to be_nil
        expect(deps[:repo].get_notice(fp2)).to be_nil
      end

      it "redirects to /events on non-HTMX clear_skipped" do
        expect(deps[:repo]).to receive(:delete_skipped_notices).and_return(2)

        post_with_csrf("/notices/clear_skipped", csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/events")
      end
    end
  end
end
