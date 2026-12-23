# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/fake_deps"
require_relative "../../support/admin_events_context"

RSpec.describe "SchoolBell event calendar sync" do
  include_context "signed-in events page"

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
end
