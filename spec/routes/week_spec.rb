# frozen_string_literal: true

require "spec_helper"
require "nokogiri"
require_relative "../support/admin_events_context"

# What the page shows for each row. spec/week_plan_spec.rb covers which rows there are.
RSpec.describe "This week page" do
  include_context "signed-in events page"

  let(:repo) { deps[:repo] }
  # A Tuesday in Term 4.
  let(:today) { Date.new(2026, 11, 3) }
  let(:mia) { { name: "Mia", year_group: "Year 3" } }
  let(:jack) { { name: "Jack", year_group: "Year 5" } }
  let(:page) { Nokogiri::HTML(last_response.body) }

  before { allow(Date).to receive(:today).and_return(today) }

  def id(number) = format("%064x", number)
  def event(number, **) = seed_notice(id(number), status: "approved", sync_status: "synced", **)

  def routine(number, **)
    seed_routine(id(number), year_groups: [], start_date: "2026-10-12", end_date: "2026-12-18",
                             effective_label: "Term 4", status: "synced", **)
  end

  def open_week(params = {})
    get "/week", params
    expect(last_response.status).to eq(200)
  end

  def text(node) = node&.text.to_s.gsub(/[[:space:]]+/, " ").strip

  # { heading => ["each row"] }, or the section's own words where it has no rows.
  def sections
    page.css("main section:has(> h3)").to_h do |section|
      rows = section.css("li").map { |row| text(row) }
      [text(section.at_css("h3")), rows.empty? ? text(section.at_css("p")) : rows]
    end
  end

  it "gives each row its names, time, place, badge and what to do", :aggregate_failures do
    repo.save_children([mia, jack])
    event(1, title: "Forms night", start_date: "2026-10-30", action_required: "Return the <form>")
    event(2, title: "Zoo", start_date: "2026-11-05", start_time: "09:00", end_time: "14:45", all_day: false,
             location: "City Zoo", year_groups: ["Year 3"], prep_notes: "Hat")
    event(3, title: "Camp", start_date: "2026-11-02", end_date: "2026-11-06", year_groups: ["Year 5"])
    event(4, title: "Concert", start_date: "2026-12-04", deadline: "2026-11-05", action_required: true,
             status: "pending")
    event(5, title: "Book fair", start_date: "2026-11-05", end_date: "2026-11-08", sync_status: "detached",
             prep_idea: "Coins")
    event(6, title: "Fun <b>run</b>", start_date: "2026-11-05", action_required: "Pay $5", prep_idea: "Cap",
             prep_idea_used: true)
    event(7, title: "Trivia", start_date: "2026-11-05", end_date: "2026-11-06", start_time: "18:00", all_day: false)
    event(8, title: "Assembly", start_date: "2026-11-05", all_day: false)
    event(9, title: "Fete", start_date: "2026-11-02", end_date: "2026-11-03", start_time: "09:00", end_time: "15:00",
             all_day: false)
    routine(20, title: "Library", effective_label: "First and third Thursday", days_of_week: ["TH"])
    repo.set_notice_to_do_done(id(6), Time.now.utc)
    open_week

    # Camp and the book fair are on for the days between.
    expect(sections).to eq(
      "Overdue" => ["Forms night Everyone Was due Fri 30 Oct: Return the <form> Mark done"],
      "Today, Tuesday 3 Nov" => ["Camp Jack On now until Fri 6 Nov", "Fete Everyone Until 3:00 PM"],
      "Thursday 5 Nov" => [
        "Concert To review Everyone Event on Fri 4 Dec Action due Mark done",
        "Library Everyone First and third Thursday",
        "Assembly Everyone Time TBC",
        "Book fair Removed from Calendar Everyone All day until Sun 8 Nov",
        "Fun <b>run</b> Everyone All day Bring / wear (AI-generated, not from the newsletter): Cap Action: Pay $5 Done",
        "Zoo Mia 9:00 AM – 2:45 PM City Zoo Bring / wear: Hat",
        "Trivia Everyone From 6:00 PM until Fri 6 Nov"
      ],
      "Monday 9 Nov" => "Nothing on"
    )
    links = page.css("li h4 a").to_h { |link| [link.text, link["href"]] }
    expect(links.slice("Forms night", "Concert", "Library")).to eq(
      "Forms night" => "/events?tab=past#notice-#{id(1)}", "Concert" => "/events?tab=pending#notice-#{id(4)}",
      "Library" => "/routines?tab=synced#routine-#{id(20)}"
    )
    expect(page.css("main form button").map { |button| button["aria-label"] })
      .to eq(["Mark done: Forms night, due Fri 30 Oct", "Mark done: Concert, due Thu 5 Nov"])
  end

  # spec/week_handout_spec.rb covers the words. Here, only that the page passes them on.
  it "puts the same words on the printout and in the text to copy, with no buttons until the script runs" do
    event(1, title: "Fun <b>run</b>", start_date: "2026-11-05", prep_notes: "Hat")
    event(2, title: "Concert", start_date: "2026-11-06", status: "pending")
    open_week

    copied = page.at_css("textarea[readonly]").text
    expect(copied).to include("Fun <b>run</b>", "Bring / wear: Hat", "Made on Tuesday 3 Nov 2026",
                              "1 item still to review isn't shown.")
    expect(text(page.at_css(".week-handout"))).to eq(copied.gsub(/^ *- /, "").gsub(/\s+/, " ").strip)
    expect(page.at_css("[data-week-share]").key?("hidden")).to be(true)
  end

  it "counts what still needs a look, and what the filters and year groups leave out" do
    repo.save_children([mia])
    repo.save_hidden_words(["Mass"], [])
    event(1, title: "Later", status: "pending", start_date: "2026-12-10")
    event(2, title: "Undated", status: "pending", start_date: nil)
    routine(3, status: "pending", days_of_week: ["TU"])
    event(4, title: "Mass", status: "pending", start_date: "2026-11-05", sync_status: "unsynced")
    event(5, title: "Mass next month", status: "pending", start_date: "2026-12-05", sync_status: "unsynced")
    routine(7, title: "Mass practice", status: "pending", sync_status: "unsynced", days_of_week: ["TU"])
    event(6, title: "Camp", start_date: "2026-11-05", year_groups: ["Year 6"])
    open_week
    counts = page.css("main a[href]").to_h { |link| [text(link), link["href"]] }

    expect(counts).to include("2 events to review" => "/events?tab=pending",
                              "1 routine to review" => "/routines?tab=pending",
                              "2 hidden by your filters" => "/settings#hidden-now",
                              "1 more for other year groups" => "/events?all=1")
    expect(text(page.at_css("main"))).not_to match(/Mass|Camp/)
  end

  it "says what is coming up in a quiet week, or that nothing is" do
    open_week
    expect(sections).to include("Tomorrow, Wednesday 4 Nov" => "Nothing on",
                                "Coming up" => "Nothing yet. Add a school newsletter to find more dates.")
    expect(last_response.body).not_to match(/to review|hidden by|other year groups|School holidays/)

    event(1, title: "Concert", start_date: "2026-12-04", deadline: "2026-11-20", year_groups: ["Year 3"])
    get "/week"
    expect(Nokogiri::HTML(last_response.body).css("#week-coming-up li").map { |row| text(row) })
      .to eq(["Concert Fri 20 Nov Year 3 Event on Fri 4 Dec Action due Mark done",
              "Concert Fri 4 Dec Year 3 All day"])

    5.times { |n| event(10 + n, title: "Day #{n}", start_date: "2026-11-05") }
    get "/week"
    expect(last_response.body).not_to include("Coming up")
  end

  it "explains the holidays, with the day children go back when it is known" do
    routines = "Routines aren't shown on days off."
    last_holidays = "#{SchoolBell::TermCalendar::NSW_TERMS.keys.max}-12-23"
    notes = { "2026-12-29" => "School holidays. Children go back on Wednesday 3 February. #{routines}",
              last_holidays => "School holidays. #{routines}", "2026-11-07" => "" }
    shown = notes.keys.to_h do |day|
      allow(Date).to receive(:today).and_return(Date.iso8601(day))
      get "/week"
      [day, text(Nokogiri::HTML(last_response.body).at_css(".week-holidays"))]
    end
    expect(shown).to eq(notes)
  end

  describe "Mark done and Undo" do
    before { event(1, title: "Library note", start_date: "2026-11-05", action_required: true) }

    def press(form)
      fields = form.css("input").to_h { |input| [input["name"], input["value"]] }
      post form["action"], fields
    end

    it "ticks with a plain form, then says so with an Undo that puts it back" do
      open_week
      press(page.at_css("main form"))
      follow_redirect!
      ticked = Nokogiri::HTML(last_response.body)
      expect(text(ticked.at_css("#week-ticked"))).to eq("Marked Library note done")
      expect(text(ticked.at_css(".week-day li"))).to eq("Library note Everyone All day To-do Done")
      undo = ticked.at_css("main form")
      expect([undo["action"], undo.at_css("button")["aria-label"]])
        .to eq(["/notices/#{id(1)}/to_do_undo", "Undo: Library note"])

      press(undo)
      expect([last_response.headers["location"], repo.get_notice(id(1))[:to_do_done_at]]).to eq(["/week", nil])
    end

    it "says nothing unless that event can be seen and its to-do is done" do
      event(2, title: "Mass", start_date: "2026-11-05", action_required: true, status: "pending",
               sync_status: "unsynced")
      event(3, title: "Skipped", start_date: "2026-11-05", action_required: true, status: "skipped")
      [1, 2, 3].each { |number| repo.set_notice_to_do_done(id(number), Time.now.utc) }
      event(4, title: "Open", start_date: "2026-11-05", action_required: true)
      repo.save_hidden_words(["Mass"], [])

      asked = { "ticked" => id(1), "hidden" => id(2), "skipped" => id(3), "open" => id(4), "gone" => id(5),
                "blank" => "", "none" => nil, "a list" => [id(1)] }
      said = asked.transform_values do |done|
        get "/week", { "done" => done }.compact
        [last_response.status, Nokogiri::HTML(last_response.body).css("#week-ticked").size]
      end
      expect(said).to eq(asked.to_h { |name, _| [name, [200, name == "ticked" ? 1 : 0]] })
    end
  end

  it "answers only a plain /week, and only when signed in" do
    get "/week/other"
    expect(last_response.status).to eq(404)
    clear_cookies
    get "/week"
    expect(last_response.headers["location"]).to eq("/auth/login")
  end
end
