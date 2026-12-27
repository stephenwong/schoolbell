# frozen_string_literal: true

require "spec_helper"
require "nokogiri"
require_relative "../support/admin_events_context"

RSpec.describe "To-dos on the Events page" do
  include_context "signed-in events page"

  let(:repo) { deps[:repo] }
  let(:day) { (Date.today + 10).iso8601 }

  def press(path, params = {})
    post_with_csrf(path, params, csrf: csrf, htmx: true)
  end

  def card = Nokogiri::HTML(last_response.body)

  describe "typed wording" do
    let(:form) do
      { "title" => "Forms", "start_date" => day, "end_date" => "", "start_time" => "", "end_time" => "",
        "location" => "", "year_groups" => "", "deadline" => "" }
    end

    before do
      seed_notice(fp1, title: "Forms", start_date: day, action_required: false)
      csrf
    end

    def save(changed, **fields)
      press("/notices/#{fp1}/edit", form.merge("changed" => changed, **fields.transform_keys(&:to_s)))
      expect(last_response.status).to eq(200)
      repo.get_notice(fp1).values_at(:action_required, :own_action)
    end

    it "turns Action needed on, and unticking clears the wording" do
      expect(save("own_action", own_action: "Pay $5")).to eq([true, "Pay $5"])
      expect(card.at_css(".action-callout").text).to include("Pay $5")
      expect(save("action_required", own_action: "Pay $5")).to eq([false, nil])
    end

    it "brings back the newsletter's text when only the wording is cleared" do
      repo.upsert_notice(fp1, title: "Forms", start_date: day, action_required: "Return the form")
      expect(card_wording(save("own_action", action_required: "1", own_action: "Pay $5"))).to eq("Pay $5")
      expect(card_wording(save("own_action", action_required: "1", own_action: ""))).to eq("Return the form")
    end

    def card_wording(_saved) = card.at_css(".action-callout span:not([class])").text

    it "counts wording as ticked when the page doesn't say what changed" do
      press("/notices/#{fp1}/edit", form.merge("own_action" => "<b>Pay</b> $5"))
      expect(repo.get_notice(fp1)).to include(action_required: true, own_action: "Pay $5")
      expect(card.at_css("input[name=own_action]")["value"]).to eq("Pay $5")
      expect(card.at_css("article")["data-search-text"]).to include("Pay $5")
    end
  end

  it "keeps the wording typed in the demo, and ticks there too" do
    csrf = csrf_token_for("/demo")
    fields = { "title" => "Excursion", "start_date" => day, "own_action" => "Pay $5",
               "changed" => "own_action,start_date" }
    post_with_csrf("/demo/notices/demo-1/edit", fields, csrf: csrf, htmx: true)
    expect(card.at_css(".action-callout").text).to include("Pay $5")
    carried = card.css("[data-demo-state] input").to_h { |input| [input["name"], input["value"]] }

    post_with_csrf("/demo/notices/demo-1/to_do_done", carried, csrf: csrf, htmx: true)
    expect(card.at_css("article")["data-todo-state"]).to eq("done")
    done = card.css("[data-demo-state] input").to_h { |input| [input["name"], input["value"]] }

    post_with_csrf("/demo/notices/demo-1/skip", done, csrf: csrf, htmx: true)
    skipped = card.css("[data-demo-state] input").to_h { |input| [input["name"], input["value"]] }
    post_with_csrf("/demo/notices/demo-1/restore", skipped, csrf: csrf, htmx: true)
    expect(card.at_css("article")["data-todo-state"]).to eq("done")
    restored = card.css("[data-demo-state] input").to_h { |input| [input["name"], input["value"]] }
    post_with_csrf("/demo/notices/demo-1/to_do_undo", restored, csrf: csrf, htmx: true)
    expect(card.at_css("article")["data-todo-state"]).to eq("open")
  end

  describe "ticking" do
    before do
      seed_notice(fp1, title: "Forms", start_date: day, action_required: "Return the form")
      csrf
    end

    it "saves the tick, takes off the badge and the coral tile, and can be undone" do
      press("/notices/#{fp1}/to_do_done")
      expect(repo.get_notice(fp1)[:to_do_done_at]).not_to be_nil
      expect(card.css(".badge-action, .date-tile-coral")).to be_empty
      expect(card.at_css("article")["data-todo-state"]).to eq("done")

      press("/notices/#{fp1}/to_do_undo")
      expect(repo.get_notice(fp1)[:to_do_done_at]).to be_nil
      expect(card.at_css("article")["data-todo-state"]).to eq("open")
    end

    it "goes back to This week only for a plain form that asks for exactly that page" do
      asked = ["/week", nil, "", "/week/", "/week?done=x", "//week", "https://school.example.edu.au/week", ["/week"]]
      went = asked.to_h do |page|
        [page, %w[to_do_done to_do_undo].map do |button|
          post_with_csrf("/notices/#{fp1}/#{button}", { "return_to" => page }.compact, csrf: csrf)
          [last_response.status, last_response.headers["location"], repo.get_notice(fp1)[:to_do_done_at].nil?]
        end]
      end
      events = [[302, "/events", false], [302, "/events", true]]
      expect(went).to eq(asked.to_h { |page| [page, events] }
                              .merge("/week" => [[302, "/week?done=#{fp1}", false], [302, "/week", true]]))

      press("/notices/#{fp1}/to_do_done", { "return_to" => "/week" })
      expect([last_response.status, card.at_css("article")["data-todo-state"]]).to eq([200, "done"])
    end

    it "stays Done on the card once it is too old to be listed" do
      repo.upsert_notice(fp2, title: "Excursion", start_date: (Date.today + 40).iso8601,
                              deadline: (Date.today - 20).iso8601, action_required: true)
      press("/notices/#{fp2}/to_do_done")
      expect(card.css(".badges .badge").map { |badge| badge.text.strip }).to eq(["Done"])
    end

    it "shows a To-do pill with the open count in place of the action chip" do
      seed_notice(fp2, title: "Late", start_date: (Date.today - 3).iso8601, action_required: true)
      get "/events"
      expect(card.at_css('[data-count="todo"]').text).to eq("2")
      expect(card.at_css("[data-meta-action]")).to be_nil
    end
  end
end
