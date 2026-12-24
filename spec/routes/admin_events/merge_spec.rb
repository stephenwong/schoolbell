# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/fake_deps"
require_relative "../../support/admin_events_context"

RSpec.describe "SchoolBell event merging" do
  include_context "signed-in events page"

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

    it "merges into the event that the card names, even if the possible duplicate has changed since" do
      seed_notice(fp2, title: "Crazy Walkathon")
      seed_notice(fp_non_htmx, title: "Sausage Sizzle")
      seed_notice(fp1, title: "Walkathon Fundraiser",
                       possible_duplicate_of: fp2, possible_duplicate_title: "Crazy Walkathon")
      get "/events"
      expect(last_response.body).to include(%(hx-vals='{"target_fingerprint": "#{fp2}"}'))

      seed_notice(fp1, possible_duplicate_of: fp_non_htmx, possible_duplicate_title: "Sausage Sizzle")
      expect(deps[:repo]).to receive(:merge_notice_into).with(fp1, fp2).and_call_original
      post_with_csrf("/notices/#{fp1}/merge", { "target_fingerprint" => fp2 }, csrf: csrf, htmx: true)
      expect(last_response.body).to include("Merged duplicate into Crazy Walkathon.")
    end

    it "redirects to /events on non-HTMX notice merge" do
      seed_notice(fp1, title: "Athletics Day", status: "pending",
                       possible_duplicate_of: fp2, possible_duplicate_title: "Sports Carnival")
      expect(deps[:repo]).to receive(:merge_notice_into).with(fp1, fp2).and_return(nil)

      post_with_csrf("/notices/#{fp1}/merge", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/events")
    end

    it "explains that there is nothing to merge once the other event is gone" do
      seed_notice(fp1, status: "pending")
      post_with_csrf("/notices/#{fp1}/merge", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to eq("The other event has been deleted, so there is nothing to merge.")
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

    # Deleting an event clears the warnings that name it, but not when it went
    # through a third event, or was deleted by an earlier version of the app.
    describe "a warning about an event that is no longer separate" do
      let(:kept_message) { "The other event is no longer separate, so this one was kept." }

      def press_merge
        post_with_csrf("/notices/#{fp1}/merge", { "target_fingerprint" => fp2 }, csrf: csrf, htmx: true)
      end

      before do
        seed_notice(fp1, title: "Athletics Carnival", start_date: (Date.today + 7).iso8601,
                         possible_duplicate_of: fp2, possible_duplicate_title: "Kindy Athletics")
      end

      def expect_warning_cleared
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include(kept_message, "Athletics Carnival")
        expect(last_response.body).not_to include("Possible duplicate of")
        expect(deps[:repo].get_notice(fp1)[:status]).to eq("pending")
      end

      it "goes when that event was merged into a third one, which was then deleted" do
        seed_notice(fp2, title: "Kindy Athletics")
        seed_notice(fp_non_htmx, title: "Kindy Athletics Day")
        deps[:repo].merge_notice_into(fp2, fp_non_htmx)
        deps[:repo].update_notice_sync(fp_non_htmx, status: "skipped")
        deps[:repo].delete_notice(fp_non_htmx)

        press_merge
        expect_warning_cleared
      end

      it "goes when that event is already part of this one" do
        seed_notice(fp2, title: "Kindy Athletics", status: "merged", merged_into: fp1)

        press_merge
        expect_warning_cleared
      end

      it "stays when it is a newer one, about another event" do
        seed_notice(fp_non_htmx, title: "Sports Day")
        seed_notice(fp1, possible_duplicate_of: fp_non_htmx, possible_duplicate_title: "Sports Day")

        press_merge
        expect(last_response.status).to eq(404)
        expect(last_response.body).to eq("One of these events has been deleted. Refresh the page and try again.")
        expect(deps[:repo].get_notice(fp1)[:possible_duplicate_of]).to eq(fp_non_htmx)
      end
    end
  end

  describe "POST /notices/deduplicate" do
    it "runs POST /notices/deduplicate and renders a summary banner on /events" do
      future = (Date.today + 7).iso8601
      seed_notice(fp1, title: "Book Week Parade", start_date: future, status: "pending")
      seed_notice(fp2, title: "Book Week Parade Reminder", start_date: future, status: "pending")
      allow(deps[:notice_deduplicator]).to receive(:run)
        .and_return({ merged: 2, routine_overlaps: 1, flagged: 1, incomplete: 0 })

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

    it "stays on the page that shows every year group" do
      %w[a b].each { |char| seed_notice(char * 64, title: "Camp Meeting", start_date: (Date.today + 7).iso8601) }
      get "/events?all=1"
      expect(last_response.body).to include('action="/notices/deduplicate?all=1"')

      post_with_csrf("/notices/deduplicate?all=1", csrf: csrf)
      expect(last_response.location).to include("/events?all=1&dedup_merged=")
    end

    it "passes a monotonic 50-second deadline to the dedup sweep" do
      expect(deps[:notice_deduplicator]).to receive(:run) do |deadline:|
        expect(deadline).to be_within(5).of(Process.clock_gettime(Process::CLOCK_MONOTONIC) + 50)
        { merged: 0, routine_overlaps: 0, flagged: 0, incomplete: 0 }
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

  it "shows the events page when a clean-up count is not valid UTF-8" do
    get "/events?dedup_merged=%FF"
    expect(last_response.status).to eq(200)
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

    it "ignores a chosen name that is blank once cleaned" do
      seed_notice(fp1, title: "Athletics Day", status: "pending")
      seed_notice(fp2, title: "Sports Carnival", status: "pending")

      post_with_csrf(
        "/notices/merge_batch",
        { "target_fingerprint" => fp1, "source_fingerprints" => [fp2], "title" => "<b> </b>", "location" => "Oval" },
        csrf: csrf, htmx: true
      )

      expect(deps[:repo].get_notice(fp1)).to include(title: "Athletics Day", location: "Oval")
    end

    it "refuses a picked date that was saved as the year 27, and keeps the good one" do
      seed_notice(fp1, title: "Cake Stall", start_date: "2027-03-11")
      seed_notice(fp2, title: "Cake Stall Day", start_date: "0027-03-12")

      post_with_csrf(
        "/notices/merge_batch",
        { "target_fingerprint" => fp1, "source_fingerprints" => [fp2], "start_date" => "0027-03-12", "end_date" => "" },
        csrf: csrf, htmx: true
      )

      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("between 2000 and 2099")
      expect(deps[:repo].get_notice(fp1)[:start_date]).to eq("2027-03-11")
    end

    it "treats fingerprints that are not valid UTF-8 as not valid" do
      [{ "target_fingerprint" => "\xFF", "source_fingerprints" => [fp2] },
       { "target_fingerprint" => fp1, "source_fingerprints" => ["\xFF"] }].each do |params|
        post_with_csrf("/notices/merge_batch", params, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
      end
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
      expect(last_response.body).to include("One of these events has been deleted")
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
end
