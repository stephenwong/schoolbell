# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

RSpec.describe "SchoolBell /settings and admin redirects" do
  include_context "rack app with fake deps"

  context "when authenticated" do
    before do
      sign_in_via_callback(mocks[:oauth])
    end

    it "renders /settings with configured timezone" do
      get "/settings"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Australia/Sydney")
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
