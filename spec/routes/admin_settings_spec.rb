# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

RSpec.describe "SchoolBell /settings and admin redirects" do
  include_context "rack app with fake deps"

  let(:csrf) { csrf_token_for("/settings") }

  context "when authenticated" do
    before do
      sign_in_via_callback(mocks[:oauth])
    end

    it "renders /settings with configured timezone and a children form" do
      get "/settings"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Australia/Sydney")
      expect(last_response.body).to include('action="/settings/children"')
      expect(last_response.body).to include('class="settings-bullets"')
      expect(last_response.body).to include('class="children-rows"')
      expect(last_response.body).to include('name="children[][name]"')
      expect(last_response.body).to include('name="children[][year_group]"')
      expect(last_response.body).to include("<option")
      expect(last_response.body).not_to include('action="/settings/year_groups"')
    end

    it "persists sanitized children and emits derived data-default-years on /events" do
      seed_notice("a" * 64, title: "Sports Day", start_date: "2099-06-10", year_groups: ["Year 2", "Year 5"])

      post_with_csrf(
        "/settings/children",
        { "children" => [
          { "name" => " <b>Jack</b> ", "year_group" => "Year 5" },
          { "name" => "Mia", "year_group" => "Year 2" },
          { "name" => "", "year_group" => "" }
        ] },
        csrf: csrf
      )
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/settings")
      expect(deps[:repo].get_children).to eq([
                                               { name: "Jack", year_group: "Year 5" },
                                               { name: "Mia", year_group: "Year 2" }
                                             ])
      expect(deps[:repo].get_default_year_groups).to eq(["Year 2", "Year 5"])

      get "/events"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('data-default-years="Year 2|Year 5"')
      expect(last_response.body).to include('data-show-all-years="false"')
      expect(last_response.body).to include("My kids' years:")
      expect(last_response.body).to include('href="/events?all=1"')
      expect(last_response.body).not_to include("data-year-chip")
      expect(last_response.body).not_to include("Kindergarten")
    end

    it "falls back to legacy default year groups on /events until children are configured" do
      seed_notice("a" * 64, title: "Sports Day", start_date: "2099-06-10", year_groups: ["Year 4"])
      deps[:repo].save_default_year_groups(["Year 4"])

      get "/events"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('data-default-years="Year 4"')
      expect(last_response.body).to include("My kids' years:")
      expect(last_response.body).to include('href="/events?all=1"')
      expect(last_response.body).not_to include("data-year-chip")
    end

    it "shows all year groups on /events?all=1 with a link back to family years" do
      seed_notice("a" * 64, title: "Sports Day", start_date: "2099-06-10", year_groups: ["Year 2"])
      deps[:repo].save_children([{ name: "Mia", year_group: "Year 2" }])

      get "/events?all=1"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Showing all year groups")
      expect(last_response.body).to include('href="/events">Show family year groups')
      expect(last_response.body).to include('data-show-all-years="true"')
      expect(last_response.body).to include('data-default-years="Year 2"')
      expect(last_response.body).not_to include("data-year-chip")
    end

    it "renders no kids years bar on /events when the saved children list is empty" do
      seed_notice("a" * 64, title: "Sports Day", start_date: "2099-06-10", year_groups: ["Year 4"])
      deps[:repo].save_default_year_groups(["Year 6"])
      deps[:repo].save_children([])

      get "/events"
      expect(last_response.status).to eq(200)
      expect(last_response.body).not_to include("My kids' years:")
      expect(last_response.body).not_to include("data-default-years")
      expect(last_response.body).not_to include("year-filter-row")
    end

    it "renders no kids years bar on /demo" do
      get "/demo"
      expect(last_response.status).to eq(200)
      expect(last_response.body).not_to include("data-default-years")
      expect(last_response.body).not_to include("year-filter-row")
      expect(last_response.body).not_to include("data-year-chip")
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
