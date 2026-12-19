# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

RSpec.describe "SchoolBell /settings and admin redirects" do
  include_context "rack app with fake deps"

  context "when authenticated" do
    before do
      sign_in_via_callback(mocks[:oauth])
    end

    it "renders /settings with configured timezone and default year group checkboxes" do
      get "/settings"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Australia/Sydney")
      expect(last_response.body).to include('action="/settings/year_groups"')
      expect(last_response.body).to include('name="year_groups[]"')
    end

    it "persists allowlisted default year groups and emits data-default-years on /events" do
      deps[:repo].upsert_notice("a" * 64, {
                                  title: "Sports Day", start_date: "2099-06-10", all_day: true,
                                  status: "pending", sync_status: "unsynced", year_groups: ["Year 2", "Year 5"]
                                })
      csrf = csrf_token_for("/settings")

      post_with_csrf(
        "/settings/year_groups",
        { "year_groups" => ["Year 2", "Year 5", "Invalid Year"] },
        csrf: csrf
      )
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/settings")
      expect(deps[:repo].get_default_year_groups).to eq(["Year 2", "Year 5"])

      get "/events"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('data-default-years="Year 2|Year 5"')
    end

    it "emits empty data-default-years on /demo" do
      get "/demo"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('data-default-years=""')
    end

    it "redirects legacy /admin/* paths to /events" do
      get "/admin/queue"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/events")
    end

    it "rejects POST requests missing a CSRF token with 403" do
      post "/notices/fp-1/skip", {}
      expect(last_response.status).to eq(403)
    end
  end
end
