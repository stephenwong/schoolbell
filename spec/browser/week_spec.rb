# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "This week in a real browser" do
  include_context "with a real browser"

  let(:repo) { deps[:repo] }

  # Before anything that reads the date. Routines only show on a school day.
  before { be_on("2026-11-03") }

  def be_on(day)
    allow(Date).to receive(:today).and_return(Date.iso8601(day))
  end

  def open_week
    sign_in
    page.visit "/week"
    expect(page).to have_css(".week-page")
  end

  def id(number) = format("%064x", number)
  def event(number, title, day, **) = seed_notice(id(number), title: title, start_date: day, status: "approved", **)

  def routine(number, title, days, **)
    seed_routine(id(number), title: title, days_of_week: days, status: "synced", effective_label: "Term 4",
                             start_date: "2026-10-12", end_date: "2026-12-18", **)
  end

  def seed_family
    repo.save_children([{ name: "Mia", year_group: "Year 3" }, { name: "Jack", year_group: "Year 5" },
                        { name: "Sam", year_group: "Kindergarten" }])
    repo.save_hidden_words(["Mass"], [])
  end

  def seed_full_week
    seed_family
    event(1, "Medical forms", "2026-10-30", action_required: true, year_groups: ["Year 5"])
    event(2, "Stage 3 Camp", "2026-11-02", end_date: "2026-11-05", year_groups: ["Year 5"], location: "Lakeside")
    event(3, "Kindergarten Orientation and Welcome Morning Tea for New and Returning Families", "2026-11-04",
          all_day: false, start_time: "09:30", end_time: "11:00", status: "pending",
          location: "https://school.example.edu.au/#{"events" * 12}")
    event(4, "Zoo Excursion", "2026-11-19", year_groups: ["Year 3"], deadline: "2026-11-05",
                                            action_required: "Return the permission note and pay online")
    event(5, "Sports Day", "2026-11-06", prep_notes: "Hat, water bottle and sunscreen", action_required: "Pay $5")
    event(6, "Book Fair", "2026-11-09", sync_status: "detached", prep_idea: "Coins", prep_idea_used: true)
    event(7, "Swim School", "2026-11-06", year_groups: ["Year 1"])
    event(8, "All Saints Mass", "2026-11-06", status: "pending")
    routine(20, "Library Day", ["TU"], year_groups: ["Year 3"], effective_label: "First and third Tuesday")
    routine(21, "Sports Uniform", %w[TU TH], year_groups: [])
    routine(22, "Band", ["TH"], year_groups: ["Year 5"], status: "pending")
  end

  def problems_at(widths)
    widths.to_h do |width|
      page.current_window.resize_to(width, 800)
      yield width
      [width, layout_problems + page.evaluate_script(<<~JS)]
        Array.from(document.querySelectorAll(".week-page *"))
          .filter((el) => el.scrollWidth > el.clientWidth && el.clientWidth > 1 && getComputedStyle(el).display !== "inline")
          .map((el) => "spills: " + el.className)
      JS
    end
  end

  {
    "full" => ["2026-11-03", :seed_full_week, ".week-overdue"],
    "quiet" => ["2026-11-03", :seed_quiet_week, "#week-coming-up li"],
    "holidays" => ["2026-12-29", :seed_quiet_week, ".week-holidays"]
  }.each do |name, (day, seed, content)|
    it "fits a #{name} week on every screen, and can be read out" do
      be_on(day)
      send(seed)
      open_week
      expect(page).to have_css(content)

      problems = problems_at([360, 375, 768, 1206]) { |width| screenshot("week-#{name}-#{width}") }
      expect(problems.values.flatten).to eq([]), problems.inspect
      viewport(:phone)
      expect(axe_violations).to eq([])
    end
  end

  it "fits the demo's sample week on a narrow phone, and ticks and undoes from the keyboard" do
    page.visit "/demo/week"
    problems = problems_at([360, 375, 768, 1206]) { |width| screenshot("week-demo-#{width}") }
    expect(problems.values.flatten).to eq([]), problems.inspect
    viewport(:phone)
    tab_to(".week-to-do-form button")
    page.driver.browser.keyboard.type(:Enter)

    expect(page).to have_css("#week-ticked:focus", exact_text: "Marked Stage 2 Zoo Excursion done")
    expect(page).to have_current_path("/demo/week?done=demo-2")
    problems = problems_at([360, 375, 768, 1206]) { |width| screenshot("week-demo-ticked-#{width}") }
    expect(problems.values.flatten).to eq([]), problems.inspect
    expect(axe_violations).to eq([])
    page.driver.browser.keyboard.type(:Tab, :Enter)
    expect(page).to have_no_css("#week-ticked")
    expect(page).to have_current_path("/demo/week")
  end

  def seed_quiet_week
    seed_family
    event(1, "Sports Day", "2026-11-06", prep_notes: "Hat")
    event(2, "Year 3 Concert", "2027-02-11", year_groups: ["Year 3"], deadline: "2027-02-05", action_required: true)
    event(3, "Swimming Carnival", "2027-02-18", end_date: "2027-02-19", status: "pending")
    routine(20, "Library Day", ["TU"], year_groups: ["Year 3"])
  end

  it "takes a keyboard from Mark done to a message about it, then to Undo" do
    seed_full_week
    open_week
    tab_to(".week-day .week-to-do-form button")
    expect(focus_outline).to eq("2px solid rgb(15, 118, 110)")
    page.driver.browser.keyboard.type(:Enter)

    expect(page).to have_css("#week-ticked:focus", exact_text: "Marked Zoo Excursion done")
    problems = problems_at([360, 375, 768, 1206]) { |width| screenshot("week-ticked-#{width}") }
    expect(problems.values.flatten).to eq([]), problems.inspect
    expect(axe_violations).to eq([])
    page.driver.browser.keyboard.type(:Tab)
    expect(page.evaluate_script("document.activeElement.getAttribute('aria-label')")).to eq("Undo: Zoo Excursion")
    page.driver.browser.keyboard.type(:Enter)
    expect(page).to have_no_css("#week-ticked")
    expect(page).to have_css("button[aria-label=\"Mark done: Zoo Excursion, due Thu 5 Nov\"]")
  end

  describe "Print and Copy as text" do
    def chrome = page.driver.browser

    # Everything a reader would see on paper.
    def paper_text
      chrome.page.command("Emulation.setEmulatedMedia", media: "print")
      page.find("body").text
    ensure
      chrome.page.command("Emulation.setEmulatedMedia", media: "")
    end

    # Chrome refuses the clipboard until it is told otherwise.
    def allow_clipboard
      chrome.command("Browser.grantPermissions", origin: page.evaluate_script("location.origin"),
                                                 browserContextId: chrome.page.context_id,
                                                 permissions: %w[clipboardReadWrite clipboardSanitizedWrite])
    end

    # On top of the full week, with something for each child on most days.
    def seed_busy_week
      seed_full_week
      event(30, "Swimming Lessons", "2026-11-04", year_groups: ["Kindergarten"], all_day: false, start_time: "10:00",
                                                  end_time: "11:30", location: "Lakeside Pool",
                                                  prep_notes: "Swimmers, towel, goggles and a plastic bag for the bus")
      event(31, "Choir Concert", "2026-11-05", year_groups: ["Year 3"], all_day: false, start_time: "18:00",
                                               end_time: "19:30", location: "School Hall", prep_idea: "White shirt",
                                               prep_idea_used: true)
      event(32, "Parent Information Evening", "2026-11-04", all_day: false, start_time: "19:00")
      event(33, "Year 5 Leadership Speeches", "2026-11-09", year_groups: ["Year 5"], all_day: false,
                                                            start_time: "09:15", action_required: "Practise at home")
      routine(40, "News Day", ["WE"], year_groups: ["Kindergarten"])
      routine(41, "Chess Club", %w[MO WE], year_groups: ["Year 5"])
      routine(42, "Home Reading", %w[MO TU WE TH FR], year_groups: ["Kindergarten"])
      routine(43, "Library Bag", ["FR"], year_groups: ["Kindergarten"])
    end

    it "prints a busy week for three children on one A4 page, with only what was added" do
      seed_busy_week
      open_week
      pdf = chrome.pdf(format: :A4, encoding: :base64).unpack1("m")
      if ENV["SCREENSHOTS"]
        FileUtils.mkdir_p(BrowserHarness::SCREENSHOT_DIR)
        File.binwrite(File.join(BrowserHarness::SCREENSHOT_DIR, "week-print.pdf"), pdf)
      end

      expect(pdf.scan(%r{/Type\s*/Page\b}).size).to eq(1)
      copied = page.find("[data-week-text]", visible: :all).value
      expect(paper_text.split).to eq(copied.gsub(/^ *- /, "").split)
      expect(copied).to include("Stage 3 Camp (Jack)", "1 item removed from Google Calendar", "2 items still to review")
      expect(copied).not_to match(/Medical|Kindergarten Orientation|Book Fair|Swim School|Mass|Band|https/)

      page.visit "/events"
      expect(paper_text).to include("Newsletters", "Routines")

      page.visit "/demo/week"
      expect(paper_text).to start_with("This week, 15–21 Oct 2030").and end_with("Made on Tuesday 15 Oct 2030")
    end

    it "prints and copies from the keyboard, and says that it copied" do
      seed_quiet_week
      open_week
      page.execute_script("window.print = () => { document.body.dataset.printed = 'yes'; }")
      allow_clipboard
      tab_to("[data-week-print]")
      chrome.keyboard.type(:Enter)
      expect(page).to have_css("body[data-printed]")
      chrome.keyboard.type(:Tab, :Enter)

      expect(page).to have_css("[role=status]", exact_text: "Copied. You can now paste it into a message.")
      clipboard = page.evaluate_async_script("navigator.clipboard.readText().then(arguments[0])")
      expect(clipboard).to eq(page.find("[data-week-text]", visible: :all).value)
      expect(clipboard).to include("Sports Day (Everyone): All day\n  Bring / wear: Hat\n")
      expect(page).to have_no_css("[data-week-text]")
    end

    it "selects the text when the browser won't copy it" do
      seed_full_week
      open_week
      # Full Chrome allows a copy after a tap, and the headless shell doesn't.
      page.execute_script("navigator.clipboard.writeText = () => Promise.reject(new Error('refused'))")
      page.click_button("Copy as text")

      expect(page).to have_css("[role=status]", exact_text: "Your browser didn't copy it. The text is selected " \
                                                            "below, so you can copy it yourself.")
      box = page.find("[data-week-text]:focus")
      selected = page.evaluate_script("document.activeElement.value.slice(document.activeElement.selectionStart, " \
                                      "document.activeElement.selectionEnd)")
      expect(selected).to eq(box.value)
      problems = problems_at([360, 1206]) { |width| screenshot("week-copy-#{width}") }
      expect(problems.values.flatten).to eq([]), problems.inspect
      expect(axe_violations).to eq([])
    end
  end

  it "shows days off, and sets a reminder to arrange care by keyboard" do
    be_on("2027-06-01")
    allow(Time).to receive(:now).and_return(Time.new(2027, 6, 1, 9))
    stub_refresh_access_token(mocks[:oauth])
    allow(mocks[:sync_service]).to receive(:add_care_reminder).and_return({ cal_event_id: "care-1" })
    seed_family
    repo.save_no_school_dates(
      [{ start_date: "2027-06-07", label: "Local show day", year_groups: ["Year 3"] },
       { start_date: "2027-06-24", end_date: "2027-06-25", label: "Building work", year_groups: [] }]
    )
    repo.save_care_reminder("2027-06-14", event_id: "e1", remind_on: "2027-06-03", now: Time.utc(2027, 5, 30))
    repo.save_care_reminder("2027-06-23", event_id: "e2", remind_on: "2027-06-09", now: Time.utc(2027, 5, 30))
    event(1, "Pupil Free Day", "2027-06-04", no_school: true)
    event(2, "Student Free Day for a school with a much longer name than usual", "2027-06-18", status: "pending")
    routine(20, "Library", ["WE"], start_date: "2027-04-27", end_date: "2027-07-02")
    open_week
    %i[desktop tablet phone].each do |size|
      viewport(size)
      screenshot("week-days-off-#{size}")
      expect(layout_problems).to eq([])
      expect(axe_violations).to eq([]) unless size == :tablet
    end

    page.find("#week-no-school button", text: "Remind me", match: :first).send_keys(:enter)
    expect(page.has_css?(":focus", text: "Reminder set for Thu 10 Jun at 7:30 PM.")).to be(true)
    screenshot("week-care-reminder-set")
    expect(page.find(".alert", text: "Reminder set for").style("margin-bottom")["margin-bottom"]).not_to eq("0px")
    expect(page.has_css?("#week-no-school .week-care", count: 3)).to be(true)
  end
end
