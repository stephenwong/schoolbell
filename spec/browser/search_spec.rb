# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "Search in a real browser" do
  include_context "with a real browser"

  def fp(char) = char * 64
  def day(offset) = (Date.today + offset).iso8601

  def search(text)
    page.find("[data-search-box]").click.set(text)
  end

  # Waits for the search after each key, so it also runs on half-typed text.
  def type_slowly(text)
    box = page.find("[data-search-box]").click
    text.each_char do |key|
      box.send_keys(key)
      wait_for_query(box.value.strip.squeeze(" "))
    end
  end

  def merge_count?(number) = page.has_css?("[data-merge-count]", exact_text: number.to_s)
  def merge_box(title) = page.find("[aria-label='Select #{title}']")
  def shown = page.all(".notice-card").map { |card| card.find(".notice-title, .skipped-title").text }
  def shows?(*titles) = page.has_css?(".notice-card", count: titles.size) && shown.sort == titles.sort
  def tab(name) = page.find("[data-status-filter=#{name}], [data-routine-status-filter=#{name}]")

  def tab?(name)
    page.has_css?("[data-status-filter=#{name}][aria-pressed=true], " \
                  "[data-routine-status-filter=#{name}][aria-pressed=true]")
  end

  # Checks several tab numbers at once: counts?(upcoming: 2, past: 0).
  def counts?(**expected)
    expected.all? do |name, number|
      page.has_css?("[data-count=#{name}], [data-routine-count=#{name}]", exact_text: number.to_s)
    end
  end

  def address = URI(page.current_url).then { |uri| [uri.path, URI.decode_www_form(uri.query.to_s).to_h, uri.fragment] }
  def focused = page.evaluate_script("document.activeElement.outerHTML")

  def highlighted
    page.evaluate_script(<<~JS)
      Array.from(CSS.highlights.get("card-search") || []).filter((r) => !r.collapsed).map((r) => r.toString())
    JS
  end

  # The address and links are updated just after the list, so wait for the last step.
  def wait_for_address(**params)
    expected = params.transform_keys(&:to_s)
    wait_until_address { |query| query == expected }
  end

  def wait_for_query(text) = wait_until_address { |query| query["q"].to_s == text }

  def wait_until_address
    page.document.synchronize(5, errors: [Capybara::ExpectationNotMet]) do
      raise Capybara::ExpectationNotMet, "address is #{address}" unless yield(address[1])
    end
  end

  before { viewport(:phone) }

  describe "matching rules" do
    card = "Junior P&C Meeting | School Hall | Bring $2 for the café and a gold coin. What a day! | " \
           "Principal’s Message | Year 5 | June | Monday 12 October 2026 | Term 4 · Week 10 | 3 November 2026"
    matches = ["junior", "jun", "MEETING hall", "p&c", "P & C meeting", "gold coin", "cafe", "principals",
               "principal's", "junior 5", "12 oct", "12th October", "oct 12", "12 oct 2026", "term 4 week 10",
               "term 4 wk 10", "week 10 term 4", "year 5", "yr 5", "years 5", "year 5 october", "monday", "3 nov",
               "october 2026", "oct 2026", "2026 october", "week 10 october 2026"]
    misses = ["eeting", "hat", "week 1", "week 4", "4 oct", "3 oct", "5 june", "junior swimming", "year 2", "202",
              "october 202", "october 2027", "june 2026"]

    before { page.visit "/demo" }

    it "finds what it should, and nothing it shouldn't" do
      # é as one character, and as e plus an accent mark. Escaped, because they look the same.
      composed = "\u00E9clair"
      split = "e\u0301clair"
      accented = [composed, split]
      rows = {
        "the card" => [card, matches, misses],
        **accented.to_h do |stored|
          ["accents stored as #{stored.dump}", ["Chocolate #{stored} stall", ["eclair", *accented], []]]
        end,
        **["P&C Meeting | Hall", "P & C Meeting | Hall", "P and C Meeting | Hall"].to_h do |text|
          ["P&C spaced as #{text}", [text, ["P&C", "P & C", "P and C", "p&c meeting", "P & C meeting"], ["P&A"]]]
        end,
        "P is not P&C" => ["Pizza lunch | Meeting point: the Canteen", ["pizza"], ["P & C meeting"]],
        "P&C's" => ["P&C\u2019s Trivia Night", ["pcs trivia", "P & C trivia"], []],
        **["Class A & B photos", "Class A&B photos", "Class A and B photos", "Class A & Class B photos"].to_h do |text|
          ["two classes in #{text}", [text, ["class a", "class b", "photos"], []]]
        end,
        "and between classes" => ["P and C Meeting for Class A and B", ["p and", "class a and class b"], []],
        "month first" => ["RSVP by October 12 to the office | Friday 6 November 2026",
                          ["October 12", "12 oct", "12th October", "oct 12 office"],
                          ["2 oct", "october 1", "12 november", "6 oct"]],
        "two dates month first" => ["Week 1 October 12, November 13", ["12 oct", "nov 13", "week 1"], []],
        "time after a date" => ["Book Parade, Thursday 14 October 9:30am", ["14 oct", "October 14"],
                                ["9 oct", "October 9"]],
        "date after a date" => ["Heats: 5 November, 6 December", ["5 nov", "6 dec"], ["6 nov", "5 dec"]],
        "number after a date" => ["Junior 5 a side, decorate 6 cupcakes", ["junior 5"], ["5 jun", "6 dec"]],
        "JavaScript's own words" => ["Bridge constructor day | Library", %w[constructor library], ["swim"]]
      }
      check = "SchoolBellSearch.textMatches(arguments[0], arguments[1])"
      wrong = rows.flat_map do |row, (text, finds, passes_over)|
        found = ->(query) { page.evaluate_script(check, text, query) }
        finds.reject(&found).map { |query| "#{row}: missed #{query}" } +
          passes_over.select(&found).map { |query| "#{row}: found #{query}" }
      end
      expect(wrong).to eq([]), wrong.join("\n")
    end

    it "treats a search with no letters or numbers as no search" do
      total = shown
      search("&!")
      expect(page.has_no_css?("[data-search-status]", text: /match/)).to be(true)
      expect(shown).to eq(total)
    end
  end

  describe "on Events" do
    before do
      deps[:repo].save_children([{ name: "Mia", year_group: "Year 3" }])
      seed_notice(fp("1"), title: "Swimming Carnival", start_date: day(7), source_quote: "Bring sunscreen")
      seed_notice(fp("2"), title: "Book Fair", start_date: day(6), location: "Library", needs_review: true)
      seed_notice(fp("3"), title: "Swim Trials", start_date: day(8), status: "approved", sync_status: "synced")
      seed_notice(fp("4"), title: "Zoo Trip", start_date: day(9), status: "skipped")
      seed_notice(fp("5"), title: "Athletics Day", start_date: day(-20))
      seed_notice(fp("6"), title: "Athletics Heats", start_date: day(-19), status: "skipped")
      seed_notice(fp("7"), title: "Junior Disco", start_date: day(-10), year_groups: ["Year 1"])
      seed_notice(fp("8"), title: "Junior Picnic", start_date: day(10), year_groups: ["Year 1"])
      sign_in
      page.visit "/events"
    end

    it "narrows the tab and every count, and restores them when cleared" do
      search("swim")
      expect(shows?("Swimming Carnival", "Swim Trials")).to be(true)
      expect(counts?(upcoming: 2, pending: 1, approved: 1, skipped: 0, past: 0)).to be(true)
      expect(page.has_no_css?("[data-meta-review]")).to be(true)
      expect(page.find("[data-search-status]", visible: :all).text(:all)).to eq("2 matches in Upcoming")

      page.find("[aria-label='Clear search']").click
      expect(shows?("Swimming Carnival", "Swim Trials", "Book Fair")).to be(true)
      expect(counts?(upcoming: 3, pending: 2, approved: 1, skipped: 1, past: 2)).to be(true)
      expect(page.has_css?("[data-meta-review]", exact_text: "1 to double-check")).to be(true)
      expect(focused).to include("data-search-box")
      expect(page.has_no_css?("[aria-label='Clear search']")).to be(true)
    end

    it "offers the tabs that have matches, and moves focus to the one opened" do
      tab("pending").click
      search("trip")
      expect(page.has_css?("[data-search-message]", exact_text: "No events to review match “trip”.")).to be(true)
      expect(page.has_no_css?("[data-search-other-page], [data-clear-all-filters]")).to be(true)

      page.click_button("Show 1 in Skipped")
      expect(shows?("Zoo Trip")).to be(true)
      expect(tab?("skipped")).to be(true)
      expect(focused).to include('data-status-filter="skipped"')
    end

    it "shows skipped past events from Show in Past, whether or not Hide skipped was on" do
      search("heats")
      page.click_button("Show 1 in Past")
      expect(shows?("Athletics Heats")).to be(true)

      page.click_button("Hide skipped")
      expect(page.has_css?("[data-search-message]", exact_text: "No past events match “heats”.")).to be(true)
      tab("upcoming").click
      page.click_button("Show 1 in Past")
      expect(shows?("Athletics Heats")).to be(true)
      expect(page.has_button?("Hide skipped")).to be(true)
    end

    it "opens other year groups on a tab that has a match" do
      search("disco")
      expect(page.has_css?("[data-search-message]", exact_text: "No events for your year groups match “disco”."))
        .to be(true)
      page.click_link("Show 1 in other year groups")
      expect(tab?("past")).to be(true)
      expect(shows?("Junior Disco")).to be(true)
      expect(address[1]).to eq("all" => "1", "q" => "disco", "tab" => "past")
    end

    it "keeps the tab for other year groups when that tab has a match" do
      tab("pending").click
      search("junior")
      page.click_link("Show 2 in other year groups")
      expect(tab?("pending")).to be(true)
      expect(shows?("Junior Picnic")).to be(true)
      expect(counts?(past: 1)).to be(true)
    end

    it "carries a search nothing matches over to Routines" do
      search("P&C 50%")
      expect(page.has_no_css?("[data-search-other-years]")).to be(true)
      seed_routine(fp("a"), title: "Chess club", year_groups: ["Year 1"])
      search("chess")
      page.click_link("Search routines")

      expect(page).to have_current_path("/routines?q=chess")
      expect(address.last).to be_nil
      expect(page.has_css?("[data-search-message]", exact_text: "No routines for your year groups match “chess”."))
        .to be(true)
      expect(page.has_no_text?("No routines yet")).to be(true)
      page.click_link("Search all year groups")
      expect(shows?("Chess club")).to be(true)

      search("swim")
      page.click_link("Search events")
      expect(page).to have_current_path("/events?all=1&q=swim")
      expect(address.last).to be_nil
      expect(shows?("Swimming Carnival", "Swim Trials")).to be(true)
    end

    it "hides the bulk actions while searching, except for ticked events" do
      bulk = "[data-bulk-action]"
      page.find("summary", text: "Actions").click
      expect(page.has_css?(bulk, count: 3)).to be(true)

      search("swim")
      page.find("summary", text: "Actions").click
      expect(page.has_no_css?(bulk)).to be(true)
      page.click_button("Select events")
      page.click_button("Select all")
      expect(page.has_button?("Add 1") && page.has_button?("Skip 1")).to be(true)
      expect(merge_box("Swimming Carnival")).to be_checked

      page.find("[aria-label='Clear search']").click
      page.find("summary", text: "Actions").click
      expect(page.has_css?(bulk, count: 3)).to be(true)
      expect(page.find("[data-clear-skipped]")["hx-confirm"]).to eq("Permanently delete all 1 skipped event?")
    end

    it "keeps the search and Undo after skipping a match" do
      search("carnival")
      expect(shows?("Swimming Carnival")).to be(true)
      page.click_button("Skip")
      expect(page.has_button?("Undo")).to be(true)
      expect(shows?("Swimming Carnival")).to be(true)
      expect(counts?(skipped: 1)).to be(true)
      expect(highlighted).to eq(["Carnival"])
    end

    it "keeps the other-page link on the search after the whole list is replaced" do
      seed_notice(fp("9"), title: "Netball", start_date: day(7), possible_duplicate_of: fp("1"),
                           possible_duplicate_title: "Swimming Carnival")
      page.visit "/events?q=netball"
      question = page.accept_confirm { page.click_button("Merge into existing") }
      expect(question).to include("keeps its own date", "only fills in what is missing, such as a start time")
      expect(page.has_css?("[data-search-message]", exact_text: "No events for your year groups match “netball”."))
        .to be(true)
      expect(page.find("[data-search-other-page]")["href"]).to end_with("/routines?q=netball")
    end

    it "unticks what a new search hides, but nothing on a tab change" do
      start_merging("Swimming Carnival", "Swim Trials", "Book Fair")
      tab("approved").click
      expect(merge_count?(3)).to be(true)

      search("swim")
      expect(merge_count?(2)).to be(true)
      page.find("[aria-label='Clear search']").click
      tab("upcoming").click
      expect(merge_box("Swimming Carnival")).to be_checked
      expect(merge_box("Book Fair")).not_to be_checked
      expect(page.has_css?(".is-merge-selected", count: 2)).to be(true)
    end

    it "brings a tick back when the finished search shows the event again" do
      december = Date.new(Date.today.year + 1, 12, 1)
      seed_notice(fp("a"), title: "Carols", start_date: (december + 27).iso8601)
      seed_notice(fp("b"), title: "Carols rehearsal", start_date: (december + 27).iso8601)
      seed_notice(fp("c"), title: "Beach day", start_date: (december + 28).iso8601)
      page.visit "/events"
      start_merging("Carols", "Carols rehearsal", "Beach day")

      type_slowly("2")
      expect(merge_count?(0)).to be(true)
      type_slowly("8 Dec")
      expect(merge_count?(2)).to be(true)
      expect(page.has_css?(".is-merge-selected", count: 2)).to be(true)

      page.find("[data-search-box]").send_keys(:escape)
      expect(shows?("Carols", "Carols rehearsal", "Beach day", "Swimming Carnival", "Swim Trials", "Book Fair"))
        .to be(true)
      expect(merge_box("Beach day")).not_to be_checked
      expect(merge_count?(2)).to be(true)
    end

    it "doesn't bring ticks back after merging is cancelled, or once a search is finished" do
      start_merging("Swimming Carnival", "Book Fair")
      type_slowly("swim")
      expect(merge_count?(1)).to be(true)
      page.find("[data-search-box]").send_keys(:enter)
      page.find("[data-search-box]").set("")
      expect(shows?("Swimming Carnival", "Swim Trials", "Book Fair")).to be(true)
      expect(merge_count?(1)).to be(true)

      # Ended from a script, because clicking Cancel leaves the box and so
      # finishes the search first.
      type_slowly("fair")
      expect(merge_count?(0)).to be(true)
      page.execute_script("SchoolBellBulkSelect.setMode(false)")
      page.find("[data-search-box]").set("")
      expect(shows?("Swimming Carnival", "Swim Trials", "Book Fair")).to be(true)
      expect(page.has_no_css?(".is-merge-selected")).to be(true)
    end

    it "updates the message and counts when the only match is deleted" do
      page.visit "/events?q=zoo&tab=skipped"
      page.accept_confirm { page.find("[aria-label='Delete Zoo Trip']").click }
      expect(page.has_css?("[data-search-message]", exact_text: "No events for your year groups match “zoo”."))
        .to be(true)
      expect(counts?(skipped: 0)).to be(true)
      expect(page.find("[data-search-status]", visible: :all).text(:all)).to eq("0 matches in Skipped")
    end

    it "shows the search message when the last event of all is deleted" do
      page.visit "/events?q=zoo&tab=skipped"
      others = ".notice-card:not(#notice-#{fp("4")})"
      page.execute_script("document.querySelectorAll('#{others}').forEach((card) => card.remove())")
      page.accept_confirm { page.find("[aria-label='Delete Zoo Trip']").click }
      expect(page.has_css?("[data-search-message]")).to be(true)
    end

    it "highlights only the words that were searched" do
      deps[:repo].save_children([{ name: "Mia", year_group: "Year 3" }])
      deps[:repo].save_newsletter("undated", { status: "ok", newsletter_title: "Sport and Library News" })
      seed_notice(fp("9"), title: "Sport for all", start_date: day(5), end_date: day(6), year_groups: ["Year 3"],
                           location: "For Street Hall", newsletter_sha256: "undated")
      page.visit "/events?q=sport"
      expect(page.has_css?(".newsletter-source-link", text: "Sport and Library News")).to be(true)
      expect(highlighted).to eq(["Sport"])
      search("for")
      expect(highlighted).to eq(%w[for For])
    end

    it "doesn't highlight buttons, labels or an idea nobody has used" do
      seed_notice(fp("9"), title: "School teddy day: bring it, use it, done, update", start_date: day(5),
                           action_required: "Pack a bag", prep_idea: "A teddy", status: "approved",
                           cal_event_id: "cal-1", sync_status: "synced")
      page.visit "/events?q=teddy"
      tab("approved").click
      expect(page.has_css?(".prep-callout-use")).to be(true)
      found = %w[teddy bring use done update].to_h { |word| [word, search(word) && highlighted] }
      expect(found).to eq(found.keys.to_h { |word| [word, [word]] })
    end

    it "highlights P&C and dates as they are printed" do
      rsvp = Date.today + 45 # Never in the same month as the other events' own dates.
      seed_notice(fp("9"), title: "P & C Meeting", start_date: day(5),
                           source_quote: rsvp.strftime("RSVP by %B %-d, please"))
      page.visit "/events?q=#{URI.encode_www_form_component("p&c")}"
      expect(shows?("P & C Meeting")).to be(true)
      expect(highlighted).to eq(["P & C"])
      search(rsvp.strftime("%-d %b").downcase)
      expect(highlighted).to eq([rsvp.strftime("%B %-d")])
    end

    it "keeps what was typed before the page's scripts were ready" do
      typed = <<~JS
        document.addEventListener("readystatechange", () => {
          if (document.readyState === "interactive") document.querySelector("[data-search-box]").value = "fair";
        });
      JS
      page.driver.browser.page.command("Page.addScriptToEvaluateOnNewDocument", source: typed)
      page.visit "/events"
      expect(shows?("Book Fair")).to be(true)
      expect(page.find("[data-search-box]").value).to eq("fair")

      page.visit "/events?q=photos"
      page.find("[data-search-box]").send_keys(:enter)
      expect(page).to have_current_path("/events?q=fair&tab=upcoming")
    end

    it "keeps the tab and the card in the address when Enter is pressed with nothing typed" do
      page.visit "/events?tab=past#notice-#{fp("1")}"
      page.find("[data-search-box]").send_keys(:enter)
      expect(page.current_url).to end_with("/events?tab=past#notice-#{fp("1")}")
    end

    it "doesn't highlight the button on a skipped event that is still in the calendar" do
      seed_notice(fp("9"), title: "Calendar Sale", start_date: day(5), status: "skipped", cal_event_id: "cal-1",
                           sync_status: "synced")
      page.visit "/events?q=calendar"
      tab("skipped").click
      expect(page.has_button?("Remove from Calendar")).to be(true)
      expect(highlighted).to eq(["Calendar"])
    end

    it "highlights matches through tab changes and sorting, but not unsearched text" do
      seed_notice(fp("9"), title: "Assembly", start_date: day(5), start_time: "09:00", all_day: false,
                           source_quote: "Year 9 leads the assembly on level 9")
      page.visit "/events"
      search("year 9 assembly")
      expect(shows?("Assembly")).to be(true)
      expect(highlighted).to contain_exactly("Assembly", "Year 9", "assembly")

      search("swim")
      expect(shows?("Swimming Carnival", "Swim Trials")).to be(true)
      expect(highlighted).to contain_exactly("Swimming", "Swim")
      page.find("[data-sort-toggle]").click
      expect(highlighted).to contain_exactly("Swimming", "Swim")
      tab("approved").click
      expect(highlighted).to eq(["Swim"])
      expect(page.find("[data-search-status]", visible: :all).text(:all)).to eq("1 match in Added")

      page.find("[aria-label='Clear search']").click
      expect(counts?(upcoming: 4)).to be(true)
      expect(highlighted).to eq([])
    end

    it "keeps the search and tab in the address, and leaves it alone without a search" do
      tab("approved").click
      expect(address).to eq(["/events", {}, nil])

      search("swim")
      wait_for_address(q: "swim", tab: "approved")
      tab("pending").click
      wait_for_address(q: "swim", tab: "pending")
      year_link = page.find("[data-search-link]")["href"]
      expect(URI.decode_www_form(URI(year_link).query).to_h).to eq("all" => "1", "q" => "swim", "tab" => "pending")

      page.driver.refresh
      expect(tab?("pending")).to be(true)
      expect(shows?("Swimming Carnival")).to be(true)
      expect(page.find("[data-search-box]").value).to eq("swim")
      expect(page.find("[data-search-link]")["href"]).to eq(year_link)

      page.click_link("Newsletters")
      expect(page).to have_current_path("/newsletters")
      page.go_back
      expect(tab?("pending")).to be(true)
      expect(shows?("Swimming Carnival")).to be(true)

      page.find("[data-search-box]").send_keys(:escape)
      wait_for_address
      expect(page.find("[data-search-link]")["href"]).to end_with("/events?all=1")
    end

    it "lets a link to one card win over a search, and cuts long searches" do
      page.visit "/events?q=zoo#notice-#{fp("2")}"
      expect(page.has_css?("#notice-#{fp("2")}")).to be(true)
      expect(page.find("[data-search-box]").value).to eq("")

      search("fair")
      wait_for_address(q: "fair", tab: "upcoming")
      expect(address.last).to be_nil

      page.visit "/events?q=#{"a" * 150}"
      expect(page.find("[data-search-box]").value.length).to eq(100)
    end
  end

  describe "on Routines" do
    before do
      seed_routine(fp("a"), title: "Library Day", days_of_week: ["TU"], effective_label: "Term 4", year_groups: [])
      seed_routine(fp("b"), title: "Band Practice", days_of_week: ["FR"], status: "synced", year_groups: [])
      seed_routine(fp("c"), title: "Library Club", days_of_week: ["WE"], status: "skipped", year_groups: [])
      sign_in
      page.visit "/routines"
    end

    it "narrows the tab and counts, follows tab changes, and survives a refresh" do
      search("library")
      expect(shows?("Library Day")).to be(true)
      expect(counts?(active: 1, pending: 1, synced: 0, skipped: 1)).to be(true)
      expect(highlighted).to eq(["Library"])

      tab("synced").click
      expect(page.has_css?("[data-search-message]", exact_text: "No added routines match “library”.")).to be(true)
      page.click_button("Show 1 in Skipped")
      expect(shows?("Library Club")).to be(true)
      expect(highlighted).to eq(["Library"])
      wait_for_address(q: "library", tab: "skipped")

      page.driver.refresh
      expect(tab?("skipped")).to be(true)
      expect(shows?("Library Club")).to be(true)

      page.find("[aria-label='Clear search']").click
      wait_for_address
      expect(counts?(active: 2, pending: 1, synced: 1, skipped: 1)).to be(true)
    end

    it "doesn't highlight how long a routine is kept" do
      seed_routine(fp("d"), title: "Calendar club", year_groups: [])
      page.visit "/routines?q=calendar"
      expect(page.has_css?(".meta-kept", text: "Not in calendar")).to be(true)
      expect(highlighted).to eq(["Calendar"])
    end

    it "finds a routine by weekday, and clears from the empty message" do
      page.find("[data-search-box]").send_keys("friday")
      expect(shows?("Band Practice")).to be(true)
      expect(focused).to include("data-search-box")
      search("nothing like this")
      expect(page.has_css?("[data-search-message]", exact_text: "No routines match “nothing like this”.")).to be(true)
      expect(page.has_no_css?("[data-search-other-years]")).to be(true)
      page.click_button("Clear search")
      expect(shows?("Library Day", "Band Practice")).to be(true)
      expect(focused).to include("data-search-box")
    end
  end

  describe "layout" do
    sizes = BrowserHarness::VIEWPORTS.merge(small: [320, 700])
    # The photo day has no date, so it never becomes a past event.
    { "/demo" => "photo", "/demo/routines" => "day" }.each do |path, found|
      it "fits #{path} at every width, with matches and without", :aggregate_failures do
        { "match" => found, "none" => "no such thing anywhere at all" }.each do |state, query|
          page.visit "#{path}?#{URI.encode_www_form(q: query)}"
          expect(page.has_css?("[data-search-status]", visible: :all, text: /match/)).to be(true)
          sizes.each do |name, size|
            page.current_window.resize_to(*size)
            where = "#{state} at #{name} width"
            expect(page.has_css?("[data-search-message]", count: state == "none" ? 1 : 0)).to be(true), where
            screenshot("search-#{path.delete_prefix("/").tr("/", "-")}-#{state}-#{name}")
            expect(layout_problems).to eq([]), "#{where}: #{layout_problems}"
          end
          viewport(:phone)
          expect(axe_violations).to eq([])
        end
      end
    end
  end
end
