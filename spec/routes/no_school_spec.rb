# frozen_string_literal: true

require "spec_helper"
require "nokogiri"
require_relative "../support/admin_events_context"

RSpec.describe "No school on event cards" do
  include_context "signed-in events page"

  let(:repo) { deps[:repo] }
  let(:day) { (Date.today + 10).iso8601 }
  let(:form) { { "title" => "Pupil Free Day", "start_date" => day, "end_date" => "", "location" => "" } }

  def press(path, params = {})
    post_with_csrf(path, params, csrf: csrf, htmx: true)
    expect(last_response.status).to eq(200)
  end

  def card = Nokogiri::HTML(last_response.body)
  def badges = card.css(".badges .badge").map { |badge| badge.text.strip }
  def box = card.at_css("input[type=checkbox][name=no_school]")
  def button = card.at_css('[hx-post$="/there_is_school"]')
  def answer = repo.get_notice(fp1)[:no_school]

  def stub_google(**result)
    stub_refresh_access_token(mocks[:oauth])
    allow(mocks[:sync_service]).to receive(:sync_event).and_return(sync_status: "synced", cal_event_id: "c1", **result)
  end

  it "asks about a likely title, and counts it once it is added", :aggregate_failures do
    seed_notice(fp1, title: "Pupil Free Day", start_date: day)
    get "/events"
    expect(badges).to include("No school?")
    expect(button&.text&.strip).to eq("There is school")
    expect(box["checked"]).to be_nil
    expect(card.at_css("article form.form-grid").text).to include("This will count as no school once you add it")

    stub_google
    press("/notices/#{fp1}/approve")
    expect(badges).to include("No school")
    expect(button).to be_nil
    expect(box["checked"]).not_to be_nil
    expect(card.at_css("article form.form-grid").text).not_to include("once you add it")
  end

  it "keeps There is school after the event is added", :aggregate_failures do
    seed_notice(fp1, title: "Pupil Free Day", start_date: day)
    press("/notices/#{fp1}/there_is_school")
    expect([answer, badges.grep(/No school/), button]).to eq([false, [], nil])

    stub_google
    press("/notices/#{fp1}/approve")
    expect(answer).to be(false)
  end

  it "keeps the other parent's yes when There is school is pressed on an old page" do
    seed_notice(fp1, title: "Pupil Free Day", start_date: day, no_school: true)
    press("/notices/#{fp1}/there_is_school")

    expect([answer, badges.grep(/No school/)]).to eq([true, ["No school"]])
  end

  it "says nothing when Google refuses the event" do
    seed_notice(fp1, title: "Pupil Free Day", start_date: day)
    stub_refresh_access_token(mocks[:oauth])
    allow(mocks[:sync_service]).to receive(:sync_event).and_raise(SchoolBell::Calendar::SyncError.new("no"))
    post_with_csrf("/notices/#{fp1}/approve", csrf: csrf, htmx: true)

    expect(answer).to be_nil
  end

  it "keeps the tick of an event that is deleted while Google answers" do
    seed_notice(fp1, title: "Pupil Free Day", start_date: day)
    seed_notice(fp2, title: "Swimming", start_date: day, no_school: true)
    stub_google
    allow(repo).to receive(:update_notice_sync).and_raise(SchoolBell::Store::NotFoundError)
    [fp1, fp2].each { |fingerprint| press("/notices/#{fingerprint}/approve") }

    expect([fp1, fp2].map { |fingerprint| repo.get_notice(fingerprint)[:no_school] }).to eq([true, true])
  end

  it "saves the box only when it was changed", :aggregate_failures do
    seed_notice(fp1, title: "Pupil Free Day", start_date: day)
    edit = ->(changed, value) { press("/notices/#{fp1}/edit", form.merge("changed" => changed, "no_school" => value)) }

    edit.call("location", "0")
    expect(answer).to be_nil
    edit.call("no_school", "1")
    expect(answer).to be(true)
    edit.call("location", "0")
    expect(answer).to be(true)
    edit.call("no_school", "0")
    expect(answer).to be(false)
  end

  describe "in the demo" do
    let(:csrf_path) { "/demo" }
    let(:sample) do
      get "/demo"
      card.css("article").find { |article| article.at_css(".notice-title")&.text&.include?("Pupil") }
    end

    def carried
      card.css("[data-demo-state] input").to_h { |input| [input["name"], input["value"]] }
    end

    it "starts with a yes, and keeps an answer while other buttons are pressed", :aggregate_failures do
      expect(sample.css(".badge").map { |badge| badge.text.strip }).to include("No school")
      path = "/demo/notices/#{sample["id"].delete_prefix("notice-")}"
      edited = { "title" => "Student free day", "start_date" => day }

      press("#{path}/edit", edited.merge("no_school" => "0", "changed" => "title,start_date,no_school"))
      expect(badges.grep(/No school/)).to eq([])
      press("#{path}/skip", carried)
      press("#{path}/restore", carried)
      press("#{path}/approve", carried)
      expect(badges.grep(/No school/)).to eq([])
    end

    it "asks about a likely title, and counts it once it is added", :aggregate_failures do
      press("/demo/notices/demo-1/edit", { "title" => "Pupil Free Day", "start_date" => day })
      expect(badges).to include("No school?")
      press("/demo/notices/demo-1/to_do_done", carried)
      expect(badges).to include("No school?")
      state = carried
      press("/demo/notices/demo-1/approve", state)
      expect(badges).to include("No school")
      press("/demo/notices/demo-1/there_is_school", state)
      expect(badges.grep(/No school/)).to eq([])
    end
  end
end
