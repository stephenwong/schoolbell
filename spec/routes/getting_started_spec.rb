# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

RSpec.describe "Getting started card" do
  include_context "rack app with fake deps"

  let(:event_fp) { "1" * 64 }
  let(:routine_fp) { "a" * 64 }
  let(:soon) { SchoolBell::TermCalendar.monday_of(Date.today + 7).iso8601 } # A weekday, as routines need one
  let(:body) { last_response.body }
  let(:card) { body[%r{<section id="getting-started".*?</section>}m] }
  let(:current_step) { card.to_s[%r{<li class="guide-step is-now".*?</li>}m].to_s }

  def seed_newsletter(status: "ok")
    seed_issue("c" * 64, status: status, source_url: "https://school.example.edu.au/enews?nid=1",
                         heading: "Newsletter 8th February, Term 1 Week 2", date: nil)
  end

  def seed_event(fingerprint = event_fp, **) = seed_notice(fingerprint, start_date: soon, **)

  def stub_calendar(method, **result)
    stub_refresh_access_token(mocks[:oauth])
    allow(mocks[:sync_service]).to receive(method)
      .and_return({ sync_status: "synced", cal_event_id: "cal-1" }.merge(result))
  end

  def htmx_post(path, params = {}) = post_with_csrf(path, params, csrf: csrf, htmx: true)

  def visit(path)
    get path
    expect(last_response.status).to eq(200)
  end

  context "when signed in" do
    before { sign_in_via_callback(mocks[:oauth]) }

    describe "step 1" do
      it "gives a new family the paste box on every page" do
        %w[/events /routines /newsletters].each do |path|
          get path
          card = last_response.body[%r{<section id="getting-started".*?</section>}m]
          expect(card).to include("Getting started", "Step 1 of 3", "Paste the web link", 'action="/newsletters/fetch"')
          expect(card).to include(%(name="return_to" value="#{path}"))
          expect(last_response.body.scan('id="newsletter-url"').size).to eq(1)
        end
      end

      it "stands in for the empty message on /events and the add form on /newsletters" do
        visit "/events"
        expect(body).not_to include("No events to review yet")
        get "/newsletters"
        expect(last_response.body).not_to include("Add a Newsletter")
      end

      it "says so when a scan found nothing" do
        seed_newsletter
        visit "/events"
        expect(current_step).to include("No events or routines yet. Try another newsletter.")
      end

      it "stays on the Newsletters page with the error when a scan fails" do
        expect_url_fetch_error("https://school.example.edu.au/bad", SchoolBell::Ingestion::UrlFetchError, "blocked")
        post_with_csrf("/newsletters/fetch", { "url" => "https://school.example.edu.au/bad" }, csrf: csrf)

        expect(last_response.status).to eq(422)
        expect(body).to include("Couldn&#39;t scan newsletter: blocked")
        expect(card).to include("Step 1 of 3", 'name="return_to" value="/newsletters"')
      end
    end

    describe "step 2" do
      before { seed_newsletter }

      it "names the newsletter and counts what there is to check, linking to the other page" do
        seed_event
        seed_event("2" * 64, title: "Book Fair")
        seed_routine(routine_fp)

        visit "/events"
        expect(card).to include("Step 2 of 3", "Newsletter 8th February, Term 1 Week 2")
        expect(current_step).to include("You have 2 events and 1 routine to check.")
        expect(current_step).to match(%r{href="/routines"[^>]*>See 1 routine<})

        get "/routines"
        expect(last_response.body).to match(%r{href="/events"[^>]*>See 2 events<})
      end

      it "names the last newsletter that worked, not a newer one that failed" do
        deps[:repo].save_newsletter("d" * 64, source_url: "https://school.example.edu.au/enews?nid=2", status: "failed",
                                              newsletter_heading: "Newsletter 15th February, Term 1 Week 3",
                                              newsletter_heading_date: "2027-02-15")
        seed_event
        visit "/events"
        expect(card).to include("Newsletter 8th February, Term 1 Week 2")
        expect(card).not_to include("Term 1 Week 3")
      end

      it "leaves out a kind with nothing to check" do
        seed_routine(routine_fp)
        visit "/routines"
        expect(current_step).to include("You have 1 routine to check.")
        expect(current_step).not_to include("See ")
      end

      it "blames the date, not the year groups, when everything is past" do
        seed_notice(event_fp, start_date: (Date.today - 7).iso8601)
        visit "/events"
        expect(current_step).to include("Everything we found is in the past.", 'href="/newsletters"')
        expect(current_step).not_to include("year groups")
      end

      it "blames the year groups when they hide everything" do
        deps[:repo].save_children([{ name: "Mia", year_group: "Year 2" }])
        seed_event(year_groups: ["Year 5"])
        visit "/events"
        expect(current_step).to include("Nothing to check for your year groups right now.", 'href="/newsletters"')
      end

      it "leaves the Newsletters page as it is" do
        seed_event
        visit "/newsletters"
        expect(card).to be_nil
        expect(body).to include("Add a Newsletter")
      end
    end

    describe "step 3" do
      before { seed_newsletter }

      it "shows a second parent what the family has added and what is left" do
        seed_event(status: "approved", cal_event_id: "cal-1", sync_status: "synced")
        seed_event("2" * 64, title: "Book Fair")
        visit "/events"
        expect(card).to include("Step 3 of 3")
        expect(current_step).to include("Your family has already added 1.", "<strong>Add to Calendar</strong>")
      end

      it "sends people to the other page when only that has items left" do
        seed_event(status: "skipped")
        seed_routine(routine_fp)
        visit "/events"
        expect(current_step).to include("There's nothing left to add on this page.", "See 1 routine")
        expect(current_step).not_to include("Add to Calendar</strong>", "already added")

        get "/routines"
        expect(last_response.body).to include("Press <strong>Add to Calendar</strong> on each one you want to keep.")
        expect(last_response.body).not_to include("nothing left to add")
      end

      it "says when nothing is left anywhere" do
        seed_event(status: "skipped")
        visit "/events"
        expect(current_step).to include("There's nothing left to add right now.", 'href="/newsletters"')
        expect(current_step).not_to include("Add to Calendar</strong>", "See ")
      end
    end

    it "suggests adding children until some are saved" do
      visit "/events"
      expect(card).to include("Only want your own kids' years?", 'href="/settings"')

      deps[:repo].save_children([{ name: "Mia", year_group: "Year 2" }])
      get "/events"
      expect(last_response.body).to include("Step 1 of 3")
      expect(last_response.body).not_to include("Only want your own kids' years?")
    end

    describe "live updates" do
      before do
        seed_newsletter
        seed_event
        seed_routine(routine_fp)
      end

      it "sends the refreshed card beside the skipped event" do
        htmx_post("/notices/#{event_fp}/skip")
        expect(body).to include(%(id="notice-#{event_fp}"))
        expect(card).to include('hx-swap-oob="true"', "Step 3 of 3", 'name="return_to" value="/events"')
      end

      it "sends the refreshed card beside a skipped routine" do
        htmx_post("/routines/#{routine_fp}/skip")
        expect(card).to include('hx-swap-oob="true"', "Step 3 of 3", 'name="return_to" value="/routines"')
      end

      it "finishes on the first calendar save, for that person only" do
        stub_calendar(:sync_event)
        htmx_post("/notices/#{event_fp}/approve")
        expect(card).to include('role="status"', "You're set up.", "See 1 routine", 'action="/settings/guide/close"')
        expect(card).not_to include("Step ")

        visit "/events"
        expect(last_response.body).not_to include("getting-started")
        expect(deps[:repo].family_settings.guide_finished?("sub-parent-1")).to be(true)
        expect(deps[:repo].family_settings.guide_finished?("sub-parent-2")).to be(false)
      end

      it "finishes on a routine save, an update, and an event added back" do
        stub_calendar(:sync_routine)
        stub_calendar(:sync_event, sync_status: "updated")
        deps[:repo].update_notice_sync(event_fp, status: "approved", cal_event_id: "cal-1", sync_status: "synced")
        seed_event("2" * 64, title: "Book Fair", status: "approved", cal_event_id: "cal-2", sync_status: "detached")

        ["/routines/#{routine_fp}/sync", "/notices/#{event_fp}/approve", "/notices/#{"2" * 64}/recreate"].each do |path|
          mocks[:store].dig("#{deps[:config].firestore_prefix}settings", "family")&.delete(:guide_finished_by)
          htmx_post(path)
          expect(last_response.body).to include("You're set up.")
          expect(deps[:repo].family_settings.guide_finished?("sub-parent-1")).to be(true)
        end
      end

      it "finishes on a reminder, but not on one that Google refuses" do
        to_do = "3" * 64
        seed_notice(to_do, start_date: (Date.today + 10).iso8601, action_required: "Return the form")
        stub_refresh_access_token(mocks[:oauth])
        allow(mocks[:sync_service]).to receive(:add_reminder).and_raise(SchoolBell::Calendar::SyncError, "boom")
        htmx_post("/notices/#{to_do}/reminder")
        expect(deps[:repo].family_settings.guide_finished?("sub-parent-1")).to be(false)

        stub_calendar(:add_reminder)
        htmx_post("/notices/#{to_do}/reminder")
        expect(last_response.body).to include("You're set up.")
        expect(deps[:repo].family_settings.guide_finished?("sub-parent-1")).to be(true)
      end

      it "finishes without HTMX too" do
        stub_calendar(:sync_event)
        post_with_csrf("/notices/#{event_fp}/approve", csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(deps[:repo].family_settings.guide_finished?("sub-parent-1")).to be(true)
      end

      it "stays open when the event is gone from the calendar" do
        stub_calendar(:sync_event, sync_status: "detached")
        htmx_post("/notices/#{event_fp}/approve")
        expect(card).to include("Step ")
        expect(deps[:repo].family_settings.guide_finished?("sub-parent-1")).to be(false)
      end

      it "stays open when the calendar save fails" do
        stub_refresh_access_token(mocks[:oauth])
        allow(mocks[:sync_service]).to receive(:sync_event).and_raise(SchoolBell::Calendar::SyncError, "boom")
        htmx_post("/notices/#{event_fp}/approve")
        expect(last_response.status).to eq(502)
        expect(body).to include("Could not sync")
        expect(card).to include("Step 2 of 3")
        expect(deps[:repo].family_settings.guide_finished?("sub-parent-1")).to be(false)
      end

      it "stays open when an added event is edited" do
        deps[:repo].update_notice_sync(event_fp, status: "approved", cal_event_id: "cal-1", sync_status: "synced")
        htmx_post("/notices/#{event_fp}/edit", { "title" => "P&C Meeting", "start_date" => soon, "all_day" => "1" })
        expect(card).to include("Step 3 of 3")
        expect(deps[:repo].family_settings.guide_finished?("sub-parent-1")).to be(false)
      end

      it "still shows the event as added when the card cannot be saved or refreshed" do
        stub_calendar(:sync_event)
        csrf
        %i[finish_guide list_routines].each do |failing|
          allow(deps[:repo]).to receive(failing).and_raise(StandardError, "firestore down")
          htmx_post("/notices/#{event_fp}/approve")
          expect(last_response.status).to eq(200)
          expect(last_response.body).to include("In Calendar")
          expect(last_response.body).not_to include("getting-started")
          allow(deps[:repo]).to receive(failing).and_call_original
        end
        expect(deps[:logger].instance_variable_get(:@io).string).to include("guide_update_failed")
      end

      it "still shows the event as added when its newsletter can't be read" do
        stub_calendar(:sync_event)
        seed_notice("d" * 64, title: "Zoo Trip", start_date: soon, newsletter_sha256: "e" * 64)
        csrf
        allow(deps[:repo]).to receive(:list_newsletters).and_raise(StandardError, "firestore down")

        htmx_post("/notices/#{"d" * 64}/approve")
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("In Calendar")
        expect(deps[:logger].instance_variable_get(:@io).string).to include("card_newsletters_failed")
      end

      describe "a change that sends the whole list back" do
        let(:id) { ->(digit) { digit.to_s * 64 } }
        let(:now) { Time.now.utc.floor(6) }

        def changes
          { "/notices/merge_batch" => { "target_fingerprint" => id[2], "source_fingerprints" => [id[3]] },
            "/notices/#{id[4]}/merge" => { "target_fingerprint" => id[2] },
            "/notices/#{id[5]}/convert_to_routine" => {},
            "/notices/skip_remaining" => { "shown" => id[1] },
            "/notices/restore_selected" => { "fingerprints" => id[1], "skipped_at" => now.iso8601(6) },
            "/notices/skip_selected" => { "fingerprints" => id[1] }, "/notices/clear_skipped" => {} }
        end

        def saved = [deps[:repo].list_notices.map { |notice| notice.slice(:title, :status) }, deps[:repo].list_routines]

        before do
          allow(Time).to receive(:now).and_return(now) # Undo needs the time of the skip.
          (2..5).each { |digit| seed_event(id[digit], title: "Event #{digit}") }
          csrf
        end

        it "still shows the list when the newsletters can't be read" do
          allow(deps[:repo]).to receive(:list_newsletters).and_raise(StandardError, "firestore down")

          changes.each do |path, params|
            expect { htmx_post(path, params) }.to(change { saved })
            expect([last_response.status, last_response.body]).to match([200, include("notice-list")]), path
          end
        end

        it "saves nothing when the family's settings can't be read" do
          allow(deps[:repo]).to receive(:family_settings).and_raise(StandardError, "firestore down")

          changes.each do |path, params|
            expect { htmx_post(path, params) }.not_to(change { saved })
            expect(last_response.status).to eq(500), path
          end
        end
      end

      it "saves nothing when the family's settings can't be read, instead of hiding a save that worked" do
        seed_routine("c" * 64, title: "Library Day")
        csrf
        allow(deps[:repo]).to receive(:family_settings).and_raise(StandardError, "firestore down")

        ["/notices/#{event_fp}", "/routines/#{"c" * 64}"].each do |path|
          htmx_post("#{path}/skip")
          expect(last_response.status).to eq(500)
        end
        expect(deps[:repo].get_notice(event_fp)[:status]).to eq("pending")
        expect(deps[:repo].get_routine("c" * 64)[:status]).to eq("pending")
      end

      it "adds no routine when the family's settings can't be read, so trying again doesn't add it twice" do
        csrf
        allow(deps[:repo]).to receive(:family_settings).and_raise(StandardError, "firestore down")

        expect { post_with_csrf("/routines", { "title" => "Band", "days_of_week" => ["MO"] }, csrf: csrf) }
          .not_to(change { deps[:repo].list_routines.size })
        expect(last_response.status).to eq(500)
      end
    end

    describe "once finished" do
      before { deps[:repo].finish_guide("sub-parent-1") }

      it "is gone from every page and brings back the usual empty states" do
        %w[/events /routines /newsletters].each do |path|
          get path
          expect(last_response.body).not_to include("getting-started")
        end
        expect(last_response.body).to include("Add a Newsletter")
        get "/events"
        expect(last_response.body).to include("No events to review yet")
      end

      it "loads nothing extra" do
        seed_event
        csrf
        expect(deps[:repo]).not_to receive(:list_routines)
        expect(deps[:repo]).not_to receive(:list_notices)
        htmx_post("/notices/#{event_fp}/skip")
        expect(last_response.body).not_to include("getting-started")
      end
    end

    describe "POST /settings/guide/close" do
      it "closes for that person and returns to the page they were on" do
        %w[/events /routines /newsletters].each do |path|
          post_with_csrf("/settings/guide/close", { "return_to" => path }, csrf: csrf)
          expect(last_response.status).to eq(302)
          expect(last_response.headers["location"]).to eq(path)
        end
        expect(deps[:repo].family_settings.guide_finished?("sub-parent-1")).to be(true)
        expect(deps[:repo].family_settings.guide_finished?("sub-parent-2")).to be(false)
      end

      it "keeps showing every year group, on a refreshed card too" do
        seed_event
        visit "/events?all=1"
        expect(card).to include('action="/settings/guide/close?all=1"')
        post "/notices/#{event_fp}/skip", {}, "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true",
                                              "HTTP_HX_CURRENT_URL" => "http://example.org/events?all=1&tab=past"
        expect(last_response.body).to include('action="/settings/guide/close?all=1"')

        post_with_csrf("/settings/guide/close?all=1", { "return_to" => "/routines" }, csrf: csrf)
        expect(last_response.headers["location"]).to eq("/routines?all=1")
      end

      it "never redirects anywhere else" do
        [nil, "https://evil.example", "//evil.example", "/newsletters/fetch", ["/routines"]].each do |value|
          post_with_csrf("/settings/guide/close", { "return_to" => value }, csrf: csrf)
          expect(last_response.headers["location"]).to eq("/events")
        end
      end

      it "needs a CSRF token" do
        post "/settings/guide/close", { "return_to" => "/events" }
        expect(last_response.status).to eq(403)
        expect(deps[:repo].family_settings.guide_finished?("sub-parent-1")).to be(false)
      end
    end
  end

  it "rejects closing when signed out" do
    post "/settings/guide/close"
    expect(last_response.status).to eq(401)
  end

  describe "the demo version" do
    it "explains the steps on demo Events and Routines without touching the database" do
      expect(deps[:repo]).not_to receive(:family_settings)
      { "/demo" => ["/demo/routines", "See routines"], "/demo/routines" => ["/demo", "See events"] }
        .each do |path, (href, label)|
        get path
        demo_card = last_response.body[%r{<section class="guide".*?</section>}m]
        expect(demo_card).to include("How SchoolBell works", "3 steps", 'href="/auth/login"', "Try it with the samples")
        expect(demo_card).to match(/href="#{href}"[^>]*>#{label}</)
        expect(demo_card).not_to include("Close", "newsletter-url")
      end
    end

    it "leaves demo Newsletters alone" do
      visit "/demo/newsletters"
      expect(body).not_to include("How SchoolBell works", "getting-started")
      expect(body).to include("Add a Newsletter")
    end
  end
end
