# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

RSpec.describe "SchoolBell /settings and admin redirects" do
  include_context "rack app with fake deps"

  let(:csrf_path) { "/settings" }

  def read_css(name) = File.read(File.expand_path("../../public/css/#{name}", __dir__))

  it "pins the compact children rows (BL-035)" do
    css = read_css("forms.css")

    expect(css[/^\.child-row \{.*?^\}/m]).to include("grid-template-columns: minmax(0, 16rem) 9.5rem;")
    expect(css[/^\.child-row \.form-field input\[type="text"\],\n\.child-row \.form-field select \{.*?^\}/m])
      .to include("height: 2.1rem;")
  end

  it "wraps long calendar IDs and groups each label with its value on phones (BL-035)" do
    expect(read_css("components.css")[/^\.settings-list dd \{.*?^\}/m]).to include("overflow-wrap: anywhere;")

    phone_rules = read_css("components.css").scan(/^@media \(max-width: 680px\) \{.*?^\}/m).last
    expect(phone_rules[/^  \.settings-list \{.*?^  \}/m]).to include("grid-template-columns: 1fr;",
                                                                     "row-gap: var(--space-2);")
    expect(phone_rules[/^  \.settings-list dd \+ dt \{.*?^  \}/m].to_s).to include("margin-top: var(--space-10);")
  end

  context "when authenticated" do
    before do
      sign_in_via_callback(mocks[:oauth])
    end

    it "renders /settings with configured timezone and a children form" do
      get "/settings"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("<title>Settings · SchoolBell</title>")
      expect(last_response.body).to include("Australia/Sydney")
      expect(last_response.body).to include('action="/settings/children"')
      expect(last_response.body).to include('class="children-rows"')
      expect(last_response.body).to include('name="children[][name]"')
      expect(last_response.body).to include('name="children[][year_group]"')
      expect(last_response.body).to include("<option")
      expect(last_response.body).not_to include('action="/settings/year_groups"')
    end

    it "lays the children out as compact rows with the column labels shown once" do
      deps[:repo].save_children([{ name: "Mia", year_group: "Year 2" }, { name: "Jack", year_group: "Year 5" }])

      get "/settings"
      body = last_response.body
      expect(body.scan('class="child-row"').size).to eq(3)
      expect(body).to include('<label for="child-name-0">Child name</label>')
      expect(body).to include('<label for="child-year-0">School year</label>')
      (1..2).each do |index|
        expect(body).to include(%(<label for="child-name-#{index}" class="sr-only">Child name</label>))
        expect(body).to include(%(<label for="child-year-#{index}" class="sr-only">School year</label>))
      end
      (0..2).each do |index|
        expect(body).to include(%(<input id="child-name-#{index}" type="text" name="children[][name]"))
        expect(body).to include(%(<select id="child-year-#{index}" name="children[][year_group]"))
      end
    end

    it "explains adding and removing children without a bullet list" do
      deps[:repo].save_children([{ name: "Mia", year_group: "Year 2" }])

      get "/settings"
      body = last_response.body
      expect(body).not_to include("settings-bullets")
      expect(body).to include('class="card-subtitle"')
      expect(body.scan('placeholder="Removed on save"').size).to eq(1)
      expect(body.scan('placeholder="Add a child"').size).to eq(1)
      expect(body).to include("To remove one, clear the name and save.")
    end

    it "offers no blank extra row at the children maximum and states the maximum (#69)" do
      deps[:repo].save_children((1..6).map { |i| { name: "Kid#{i}", year_group: "Year #{i}" } })

      get "/settings"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("up to 6 children")
      expect(last_response.body.scan('name="children[][name]"').size).to eq(6)
    end

    it "offers one blank row below the children maximum (#69)" do
      get "/settings"
      expect(last_response.status).to eq(200)
      expect(last_response.body.scan('name="children[][name]"').size).to eq(1)
    end

    it "shows Not connected for a token shell without an encrypted refresh token (#130)" do
      allow(deps[:oauth]).to receive(:oauth_token_record)
        .and_return({ sub: "sub-parent-1", encrypted_refresh_token: nil })

      get "/settings"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Not connected")
      expect(last_response.body).not_to include("Connected")
    end

    it "shows Connected for a token shell with an encrypted refresh token (#130)" do
      allow(deps[:oauth]).to receive(:oauth_token_record)
        .and_return({ sub: "sub-parent-1", encrypted_refresh_token: "encrypted-token" })

      get "/settings"
      expect(last_response.body).to include("Connected")
      expect(last_response.body).not_to include("Not connected")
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
      expect(deps[:repo].family_settings.children).to eq([
                                                           { name: "Jack", year_group: "Year 5" },
                                                           { name: "Mia", year_group: "Year 2" }
                                                         ])
      expect(deps[:repo].family_settings.default_year_groups).to eq(["Year 2", "Year 5"])

      get "/events"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('data-default-years="Year 2|Year 5"')
      expect(last_response.body).to include('data-show-all-years="false"')
      expect(last_response.body).to include("My kids' years:")
      expect(last_response.body).to include('href="/events?all=1"')
      expect(last_response.body).not_to include("data-year-chip")
      expect(last_response.body).not_to include("Kindergarten")
    end

    it "re-renders settings with an error and submitted rows when over the children maximum without saving" do
      previous = [{ name: "PreviousKid", year_group: "Year 2" }]
      deps[:repo].save_children(previous)
      expect(deps[:repo]).not_to receive(:save_children)
      children = (1..7).map { |i| { "name" => "Kid#{i}", "year_group" => "Year 1" } }

      post_with_csrf("/settings/children", { "children" => children }, csrf: csrf)

      expect(last_response.status).to eq(422)
      expect(last_response.body).to include(
        '<div class="alert alert-danger" role="alert">You can save up to 6 children. ' \
        "Please remove the extra children and try again.</div>"
      )
      expect(last_response.body).to include("Kid7")
      expect(deps[:repo].family_settings.children).to eq(previous)
    end

    describe "a child without a school year" do
      let(:mia) { { name: "Mia", year_group: "Year 2" } }

      before { deps[:repo].save_children([mia]) }

      def save_children(*rows)
        children = rows.map { |name, year| { "name" => name, "year_group" => year } }
        post_with_csrf("/settings/children", { "children" => children }, csrf: csrf)
        last_response
      end

      it "is asked about, not dropped, and nothing else is saved yet" do
        response = save_children(["Mia", "Year 3"], ["Jack", ""])

        expect(response.status).to eq(422)
        expect(response.body).to include("Choose a school year for Jack. To remove a child, clear the name.")
        expect(response.body).to include('value="Mia"', 'value="Jack"', '<option value="Year 3" selected>')
        expect(deps[:repo].family_settings.children).to eq([mia])
      end

      it "stays saved when their year is cleared, because only clearing the name removes them" do
        expect(save_children(["Mia", ""]).status).to eq(422)
        expect(deps[:repo].family_settings.children).to eq([mia])

        expect(save_children(["", "Year 2"]).status).to eq(302)
        expect(deps[:repo].family_settings.children).to eq([])
      end

      it "opens Settings when the address of the refused save is opened again" do
        get "/settings/children"
        expect(last_response.headers["location"]).to end_with("/settings")
      end
    end

    it "saves seven submitted rows when they contain a duplicate child so only six distinct children remain" do
      children = (1..6).map { |i| { "name" => "Kid#{i}", "year_group" => "Year 1" } }
      children << { "name" => "Kid1", "year_group" => "Year 1" }

      post_with_csrf("/settings/children", { "children" => children }, csrf: csrf)

      expect(last_response.status).to eq(302)
      expect(deps[:repo].family_settings.children.size).to eq(6)
    end

    it "does not count blank or invalid rows towards the maximum distinct children" do
      children = (1..6).map { |i| { "name" => "Kid#{i}", "year_group" => "Year 1" } }
      children << { "name" => "", "year_group" => "Year 2" }
      children << { "name" => "Kid7", "year_group" => "Not A Year" }

      post_with_csrf("/settings/children", { "children" => children }, csrf: csrf)

      expect(last_response.status).to eq(302)
      expect(deps[:repo].family_settings.children.map { |child| child[:name] }).to eq(%w[Kid1 Kid2 Kid3 Kid4 Kid5 Kid6])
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
