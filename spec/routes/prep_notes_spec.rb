# frozen_string_literal: true

require "spec_helper"
require "nokogiri"
require_relative "../support/admin_events_context"

RSpec.describe "What to bring or wear, on the Events page" do
  include_context "signed-in events page"

  let(:repo) { deps[:repo] }
  let(:day) { (Date.today + 10).iso8601 }
  let(:csrf) { csrf_token_for("/events") }
  let(:form) do
    { "title" => "Swimming", "start_date" => day, "end_date" => "", "start_time" => "", "end_time" => "",
      "location" => "", "year_groups" => "", "deadline" => "" }
  end

  def press(path, params = {})
    post_with_csrf(path, params, csrf: csrf, htmx: true)
    expect(last_response.status).to eq(200)
  end

  def card = Nokogiri::HTML(last_response.body)

  def line = card.at_css(".prep-callout")&.text.to_s.split.join(" ")

  def box = card.at_css("input[name=prep_notes]")["value"]

  def search_text = card.at_css("article")["data-search-text"]

  def seed(**overrides)
    seed_notice(fp1, title: "Swimming", start_date: day, **overrides)
  end

  it "shows a stated note without the AI note, in the edit box and in search" do
    seed(prep_notes: "Wear orange", prep_idea: "Towel")
    get "/events"

    expect(line).to eq("Bring / wear: Wear orange")
    expect(box).to eq("Wear orange")
    expect(search_text).to include("Wear orange")
    expect(search_text).not_to include("Towel")
  end

  it "shows an idea with the AI note and leaves it out of the box and search until it is used" do
    seed(prep_idea: "Swimmers, towel")
    get "/events"

    expect(line).to eq("Bring / wear idea: Swimmers, towel AI-generated, not from the newsletter Use this")
    expect([box, search_text.include?("Swimmers")]).to eq(["", false])

    press("/notices/#{fp1}/use_idea")
    expect(line).to eq("Bring / wear idea: Swimmers, towel AI-generated, not from the newsletter")
    expect([box, search_text.include?("Swimmers")]).to eq(["Swimmers, towel", true])
    expect(card.at_css(".prep-box-note").text).to eq("AI-generated, not from the newsletter")
  end

  it "asks for Update Calendar on an added event" do
    seed(prep_idea: "Towel", status: "approved", cal_event_id: "c1")
    get "/events"
    expect(line).to end_with("Use this Then press Update Calendar")

    press("/notices/#{fp1}/use_idea")
    expect(card.at_css(".prep-message").text).to include("press Update Calendar")
  end

  it "asks for no Update Calendar once the calendar entry has gone" do
    seed(prep_idea: "Towel", status: "approved", cal_event_id: "c1", sync_status: "detached")
    get "/events"
    expect(line).to end_with("Use this")

    press("/notices/#{fp1}/use_idea")
    expect(card.at_css(".prep-message")).to be_nil
  end

  it "shows a note that a scan saved while Use this was being pressed" do
    seed(prep_idea: "Towel")
    csrf
    allow(repo).to receive(:use_notice_prep_idea) do
      seed(prep_notes: "Wear red")
      raise ArgumentError, "There is no suggestion to use any more."
    end
    press("/notices/#{fp1}/use_idea")

    expect(line).to eq("Bring / wear: Wear red")
  end

  it "shows the card with a message when there is no longer an idea to use" do
    seed(prep_notes: "Wear red", prep_idea: "Towel")
    press("/notices/#{fp1}/use_idea")

    expect(line).to eq("Bring / wear: Wear red")
    expect(card.at_css(".prep-message").text).to include("no suggestion to use")
    expect(repo.get_notice(fp1)[:prep_idea_used]).to be(false)
  end

  it "saves typed words, cleaned, and keeps a used idea when another field changes" do
    seed(prep_idea: "Towel")
    press("/notices/#{fp1}/use_idea")
    press("/notices/#{fp1}/edit", form.merge("title" => "Swim", "prep_notes" => "Towel", "changed" => "title"))
    expect(repo.get_notice(fp1)).to include(prep_notes: nil, prep_idea_used: true)

    press("/notices/#{fp1}/edit", form.merge("prep_notes" => "<b>Goggles</b>", "changed" => "prep_notes"))
    expect(repo.get_notice(fp1)).to include(prep_notes: "Goggles", prep_idea_used: false)
    expect(line).to eq("Bring / wear: Goggles")
  end

  it "saves the note chosen in the merge dialog" do
    seed(prep_notes: "Wear red")
    seed_notice(fp2, title: "Swim", start_date: day, prep_notes: "Wear blue")
    get "/events"
    expect(card.css("[data-merge-prep]").map { |node| node["data-merge-prep"] })
      .to contain_exactly("Wear red", "Wear blue")

    press("/notices/merge_batch", { "target_fingerprint" => fp1, "source_fingerprints" => [fp2],
                                    "prep_notes" => "Wear blue" })
    expect(repo.get_notice(fp1)[:prep_notes]).to eq("Wear blue")
  end

  describe "in the demo" do
    let(:csrf) { csrf_token_for("/demo") }

    def carried = card.css("[data-demo-state] input").to_h { |input| [input["name"], input["value"]] }

    def demo(action, params = {}) = press("/demo/notices/demo-2/#{action}", params)

    def fields = form.merge("title" => "Zoo")

    it "keeps a used idea through a title edit, and drops the AI note for typed words" do
      demo("use_idea")
      expect(line).to include("AI-generated")

      demo("edit", carried.merge(fields).merge("prep_notes" => box, "changed" => "title"))
      expect(line).to include("Bring / wear idea:", "AI-generated")

      demo("edit", carried.merge(fields).merge("prep_notes" => "Hat", "changed" => "prep_notes"))
      expect(line).to eq("Bring / wear: Hat")

      demo("skip", carried)
      demo("restore", carried)
      expect(line).to eq("Bring / wear: Hat")
    end
  end
end
