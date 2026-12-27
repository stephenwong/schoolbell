# frozen_string_literal: true

require "spec_helper"
require "nokogiri"
require_relative "../support/fake_deps"

RSpec.describe "No-school dates in Settings" do
  include_context "rack app with fake deps"

  let(:csrf_path) { "/settings" }
  let(:repo) { deps[:repo] }

  before { sign_in_via_callback(mocks[:oauth]) }

  def row(start, label = "Show day", finish: "", years: [])
    { "start_date" => start, "end_date" => finish, "label" => label, "year_groups" => years }
  end

  def page = Nokogiri::HTML(last_response.body)

  # `shown` is what the page listed when it was opened.
  def save(*rows, shown: [])
    post_with_csrf("/settings/no_school_dates", { "no_school_dates" => rows, "shown" => ["", *shown] }, csrf: csrf)
  end

  def saved
    repo.family_settings.no_school_dates.map { |date| date.values_at(:start_date, :end_date, :label, :year_groups) }
  end

  def refusal
    expect(last_response.status).to eq(422)
    page.at_css(".no-school-dates [role=alert]")&.text&.strip
  end

  it "saves, changes and removes rows, nearest first" do
    show = row("2027-06-14", "<b>Show</b> day", finish: "2027-06-14", years: ["Year 5", "Year 3", "Year 99"])
    save(show, row("2027-03-01", "", finish: "2027-03-05"), row("", ""))
    expect(last_response.status).to eq(302)
    expect(saved).to eq([["2027-03-01", "2027-03-05", nil, []], ["2027-06-14", nil, "Show day", ["Year 3", "Year 5"]]])

    get "/settings"
    rows = page.css(".no-school-row")
    expect(rows.size).to eq(3)
    expect(rows[1].css("input[checked]").map { |box| box["value"] }).to eq(["Year 3", "Year 5"])

    week = row("2027-03-01", finish: "2027-03-05")
    save(week, row(""), shown: [row("2027-03-01", "", finish: "2027-03-05"),
                                row("2027-06-14", years: ["Year 3", "Year 5"])])
    expect(saved).to eq([["2027-03-01", "2027-03-05", "Show day", []]])
  end

  # The other parent's whole save lands just before this one is written.
  def save_during(method, path, others, mine)
    token = csrf
    allow(repo).to receive(method).and_wrap_original do |original, *args, &block|
      allow(repo).to receive(method).and_call_original
      post_with_csrf(path, others, csrf: token)
      original.call(*args, &block)
    end
    post_with_csrf(path, mine, csrf: token)
    expect(last_response.status).to eq(302)
  end

  it "keeps both parents' changes when they save at the same moment, here and in the other lists" do
    save_during(:save_no_school_dates, "/settings/no_school_dates",
                *[row("2027-03-01"), row("2027-04-01")].map { |day| { "no_school_dates" => [day], "shown" => [""] } })
    save_during(:save_children, "/settings/children", *%w[Mia Jack].map do |name|
      { "children" => [{ "name" => name, "year_group" => "Year 3" }], "shown" => [""] }
    end)
    save_during(:save_hidden_words, "/settings/hidden_words", *%w[mass band].map do |word|
      { "hidden_words" => word, "keep_words" => "", "shown_hidden_words" => "", "shown_keep_words" => "" }
    end)

    settings = repo.family_settings
    expect([settings.no_school_dates.size, settings.children.size, settings.hidden_words.sort])
      .to eq([2, 2, %w[band mass]])
  end

  it "keeps the other parent's changes" do
    first = row("2027-03-01", "Camp")
    repo.save_no_school_dates([{ start_date: "2027-03-01", label: "Camp" },
                               { start_date: "2027-05-03", label: "Fair" }])
    save(first, row("2027-06-14"), shown: [first])
    expect(saved.map { |date| date[2] }).to eq(["Camp", "Fair", "Show day"])

    # Both changed the same row, so the later save wins.
    save(row("2027-03-01", "Year 3 camp"), shown: [row("2027-03-01", "Old name")])
    expect(saved.map { |date| date[2] }).to eq(["Year 3 camp", "Fair", "Show day"])
  end

  it "keeps a date the other parent added for the same first day as an edited one" do
    camp = row("2027-03-01", "Camp", years: ["Year 5"])
    repo.save_no_school_dates([{ start_date: "2027-03-01", label: "Camp", year_groups: ["Year 5"] },
                               { start_date: "2027-03-01", label: "Excursion", year_groups: ["Year 2"] }])
    save(camp.merge("label" => "Year 5 camp"), shown: [camp])

    expect(saved.map { |date| date[2] }).to contain_exactly("Year 5 camp", "Excursion")
  end

  it "saves nothing it can't use, says why and keeps what was typed", :aggregate_failures do
    refused = {
      row("2027-06-14", finish: "2027-06-11") => "The last day can't be before the first day (Show day).",
      row("2027-06-01", finish: "2027-07-31") => "One range can last up to 60 days (Show day).",
      row("", "Fair") => "Choose a first day (Fair).",
      row("", "", years: ["Year 5"]) => "Choose a first day.",
      row("0027-06-14") => "Enter dates between 2000 and 2099 (Show day)."
    }
    expect(refused.keys.to_h { |typed| [typed, save(typed) && refusal] }).to eq(refused)
    expect(page.at_css("input[name='no_school_dates[][label]']")["value"]).to eq("Show day")
    expect(saved).to eq([])

    save(row("2027-06-01", finish: "2027-07-30"))
    expect(saved.size).to eq(1)
  end

  # Presses Save on the page that a refused save sent back.
  def save_again(last_day: nil)
    form = page.at_css(".no-school-form")
    form.at_css("input[name='no_school_dates[][end_date]']")["value"] = last_day if last_day
    inputs = form.css("input").reject { |input| input["type"] == "checkbox" && !input["checked"] }
    typed = inputs.reject { |input| input["name"] == "_csrf" }.map { |input| [input["name"], input["value"].to_s] }
    post_with_csrf("/settings/no_school_dates", Rack::Utils.parse_nested_query(URI.encode_www_form(typed)), csrf: csrf)
  end

  it "keeps the other parent's new date when a refused save is corrected" do
    token = csrf
    repo.save_no_school_dates([{ start_date: "2027-08-02", label: "Fair" }])
    post_with_csrf("/settings/no_school_dates",
                   { "no_school_dates" => [row("2027-06-14", finish: "2027-06-11")], "shown" => [""] }, csrf: token)
    expect(refusal).to include("The last day can't be before")
    save_again(last_day: "2027-06-15")

    expect(last_response.status).to eq(302)
    expect(saved.map { |date| date[2] }).to eq(["Show day", "Fair"])
  end

  it "still asks for a first day when a refused save that also cleared a row is sent again" do
    repo.save_no_school_dates([{ start_date: "2027-03-01" }])
    save(row("", ""), row("", "Fair"), shown: [row("2027-03-01", "")])
    expect(refusal).to eq("Choose a first day (Fair).")
    save_again

    expect(refusal).to eq("Choose a first day (Fair).")
  end

  it "stops at 30 rows, and then offers no empty one" do
    dates = Array.new(31) { |i| row((Date.new(2027, 3, 1) + i).iso8601) }
    save(*dates)
    expect(refusal).to eq("You can save up to 30 dates. Please remove some and try again.")
    repo.save_no_school_dates([{ start_date: "2027-08-02" }])
    save(*dates.first(30))
    expect(refusal).to eq("You can save up to 30 dates, and the other parent has added some since you opened " \
                          "this page. Please remove some and try again.")
    repo.save_no_school_dates([])
    save(*dates.first(30))
    get "/settings"
    expect(page.css(".no-school-row").size).to eq(30)
  end

  it "lists the public holidays still to come, and says which are worked out" do
    allow(Date).to receive(:today).and_return(Date.new(2027, 4, 1))
    get "/settings"
    holidays = page.css(".public-holidays li").map { |item| item.text.gsub(/\s+/, " ").strip }

    expect(holidays.first(2)).to eq(["Mon 26 Apr 2027 Anzac Day holiday", "Mon 14 Jun 2027 King's Birthday"])
    expect(holidays).to include("Tue 25 Apr 2028 Anzac Day (expected)")
  end

  it "opens Settings when the address of a refused save is opened again" do
    get "/settings/no_school_dates"
    expect(last_response.headers["location"]).to end_with("/settings")
  end
end
