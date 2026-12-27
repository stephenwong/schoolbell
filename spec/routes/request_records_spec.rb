# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

RSpec.describe "Firestore reads per request" do
  include_context "rack app with fake deps"

  let(:repo) { deps[:repo] }

  before do
    sign_in_via_callback(mocks[:oauth])
    repo.save_newsletter("c" * 64, source_url: "https://school.example.edu.au/enews?nid=1", status: "ok")
    seed_notice("1" * 64, start_date: (Date.today + 7).iso8601, newsletter_sha256: "c" * 64)
    csrf
    %i[family_settings list_newsletters list_notices list_routines].each do |read|
      allow(repo).to receive(read).and_call_original
    end
  end

  # The prompt about routines that are out of date needs both lists (BL-037).
  %w[/events /routines /routines/out_of_date /settings].each do |path|
    it "reads events and routines once for #{path}" do
      2.times do |number|
        seed_routine(number.to_s * 64, title: "Library", days_of_week: ["MO"], status: "synced", sync_status: "synced",
                                       cal_event_id: "cal-#{number}")
      end
      get path

      expect(last_response.status).to eq(200)
      %i[family_settings list_notices list_routines].each { |read| expect(repo).to have_received(read).once }
    end
  end

  %w[/events /routines /newsletters].each do |path|
    it "reads family settings and newsletters once for #{path}" do
      get path

      expect(last_response.status).to eq(200)
      expect(repo).to have_received(:family_settings).once
      expect(repo).to have_received(:list_newsletters).once
    end
  end

  it "reads settings, events and routines once for /week, and no newsletters" do
    get "/week"

    expect(last_response.status).to eq(200)
    %i[family_settings list_notices list_routines].each { |read| expect(repo).to have_received(read).once }
    expect(repo).not_to have_received(:list_newsletters)
  end

  it "reads them once when an event is skipped, card and guide included" do
    post_with_csrf("/notices/#{"1" * 64}/skip", csrf: csrf, htmx: true)

    expect(last_response.body).to include("getting-started")
    expect(repo).to have_received(:family_settings).once
    expect(repo).to have_received(:list_newsletters).once
  end
end
