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
        held_back = "find button[type='submit'], #notice-list button, #notice-list .form-grid input,"
        expect(last_response.body).to include(%(hx-disabled-elt="#{held_back}))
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
        expect(last_response.body).to include("data-hide-past-skipped hidden")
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
        held_back = "#notice-list button, #notice-list .form-grid input, [hx-target='#notice-list']"
        expect(last_response.body).to include(%(hx-disabled-elt="#{held_back}"))
      end

      it "shows a no-duplicates message when dedup sweep finds nothing" do
        get "/events?dedup_merged=0&dedup_routines=0&dedup_flagged=0"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("No duplicate events found.")
      end

      it "says so when some events could not be checked" do
        get "/events?dedup_merged=0&dedup_routines=0&dedup_flagged=0&dedup_incomplete=1"
        expect(last_response.body).to include("Some events could not be checked. Please try again.")
        expect(last_response.body).not_to include("No duplicate events found.")

        get "/events?dedup_merged=2&dedup_routines=0&dedup_flagged=0&dedup_incomplete=1"
        expect(last_response.body).to include("Merged 2 duplicate events. Some events could not be checked.")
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

      it "refuses a date it can't read, or in another century, instead of dropping it" do
        seed_notice(fp1, start_date: "2027-03-10", end_date: "2027-03-12", deadline: "2027-02-25")
        form = { "title" => "Camp", "start_date" => "2027-03-10", "end_date" => "2027-03-12" }

        { "start_date" => "0027-03-11", "end_date" => "2027-99-99", "deadline" => "2127-02-25" }.each do |field, typed|
          post_with_csrf("/notices/#{fp1}/edit", form.merge(field => typed), csrf: csrf, htmx: true)
          expect([last_response.status, last_response.body]).to eq([422, "Enter dates between 2000 and 2099"])
        end
        expect(deps[:repo].get_notice(fp1)).to include(start_date: "2027-03-10", end_date: "2027-03-12",
                                                       deadline: "2027-02-25")
      end

      it "strips HTML tags and clears invalid times on notice edit" do
        seed_notice

        post_with_csrf(
          "/notices/#{fp1}/edit",
          {
            "title" => "<b>P&C</b> AGM\u0000",
            "start_date" => "2026-06-10",
            "start_time" => "25:99",
            "end_time" => "",
            "location" => "<script>x</script>Hall",
            "year_groups" => "Year 1, <b>Year 2</b>"
          },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(200)
        updated = deps[:repo].get_notice(fp1)
        expect(updated[:title]).to eq("P&C AGM")
        expect(updated[:start_time]).to be_nil
        expect(updated[:year_groups]).to eq(["Year 1", "Year 2"])
      end

      it "keeps the old name when the new one is blank once cleaned" do
        seed_notice(fp1, title: "P&C Meeting")

        ["   ", "<b></b>"].each do |blank|
          post_with_csrf("/notices/#{fp1}/edit", { "title" => blank }, csrf: csrf, htmx: true)
          expect(last_response.status).to eq(422)
          expect(last_response.body).to eq("Enter a name")
        end
        expect(deps[:repo].get_notice(fp1)[:title]).to eq("P&C Meeting")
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

      it "puts an event that is still in the calendar back under Added" do
        seed_notice(fp1, status: "approved", sync_status: "synced", cal_event_id: "gcal-1", details_updated: true)

        post_with_csrf("/notices/#{fp1}/skip", csrf: csrf)
        post_with_csrf("/notices/#{fp1}/restore", csrf: csrf, htmx: true)

        expect(deps[:repo].get_notice(fp1)[:status]).to eq("approved")
        expect(last_response.body).to include("Update Calendar", "Updated in newsletter")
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

    it "offers to merge a possible duplicate only while the event is not in the calendar" do
      flagged = { possible_duplicate_of: fp_non_htmx, possible_duplicate_title: "Fair" }
      seed_notice(fp1, title: "Fete", **flagged)
      get "/events"
      expect(last_response.body).to include("Merge into existing")

      seed_notice(fp1, title: "Fete", status: "approved", sync_status: "synced", cal_event_id: "gcal-1", **flagged)
      get "/events"
      expect(last_response.body).not_to include("Merge into existing")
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

      it "brings back a routine that was skipped before, instead of hiding both" do
        seed_notice(fp1, title: "Library Day", start_date: "2026-11-17", year_groups: ["Year 3"], likely_routine: true)
        routine = { title: "Library Day", year_groups: ["Year 3"], days_of_week: ["TU"] }
        routine_id = SchoolBell::Dedup::Deduper.routine_fingerprint(routine)
        deps[:repo].upsert_routine(routine_id, routine)
        deps[:repo].update_routine_sync(routine_id, status: "skipped")

        post_with_csrf("/notices/#{fp1}/convert_to_routine", csrf: csrf, htmx: true)

        expect(deps[:repo].get_routine(routine_id)[:status]).to eq("pending")
      end

      it "brings a skipped routine back as added while Google Calendar still has it" do
        seed_notice(fp1, title: "Library Day", start_date: "2026-11-17", year_groups: ["Year 3"], likely_routine: true)
        routine = { title: "Library Day", year_groups: ["Year 3"], days_of_week: ["TU"],
                    start_date: "2026-10-13", end_date: "2026-12-18" }
        routine_id = SchoolBell::Dedup::Deduper.routine_fingerprint(routine)
        deps[:repo].upsert_routine(routine_id, routine)
        deps[:repo].update_routine_sync(routine_id, status: "skipped", sync_status: "synced", cal_event_id: "gcal-1")

        post_with_csrf("/notices/#{fp1}/convert_to_routine", csrf: csrf, htmx: true)

        expect(deps[:repo].get_routine(routine_id)).to include(status: "synced", cal_event_id: "gcal-1")
      end

      it "redirects to /routines on non-HTMX convert_to_routine" do
        seed_notice(fp1, title: "Library Day", start_date: "2026-11-11", status: "pending", likely_routine: true)
        post_with_csrf("/notices/#{fp1}/convert_to_routine", csrf: csrf, htmx: false)
        expect(last_response.status).to eq(302)
        expect(last_response.location).to end_with("/routines")
      end

      it "doesn't offer it for a weekend or undated event, which can't be a weekday routine" do
        seed_notice(fp1, title: "Undated", start_date: nil, status: "pending", likely_routine: true)
        seed_notice(fp2, title: "Weekend Fair", start_date: "2026-11-14", status: "pending", likely_routine: true)

        get "/events"
        expect(last_response.body).to include("Looks like a routine")
        expect(last_response.body).not_to include("Convert to Routine")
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

    describe "POST /notices/:fp/delete" do
      it "deletes a skipped notice via HTMX and returns an empty body" do
        seed_notice(fp1, title: "Old Assembly", status: "skipped")

        post_with_csrf("/notices/#{fp1}/delete", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to eq("")
        expect(deps[:repo].get_notice(fp1)).to be_nil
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

        post_with_csrf("/notices/#{fp1}/delete", csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/events")
        expect(deps[:repo].get_notice(fp1)).to be_nil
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
        seed_notice(fp1, title: "Old Assembly", start_date: (Date.today + 7).iso8601, status: "skipped")

        post_with_csrf("/notices/clear_skipped", csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/events")
        expect(deps[:repo].get_notice(fp1)).to be_nil
      end
    end
  end
end
