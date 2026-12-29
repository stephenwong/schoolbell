# frozen_string_literal: true

require "spec_helper"
require "nokogiri"
require_relative "../support/fake_deps"
require_relative "../support/invalid_utf8"

RSpec.describe "SchoolBell /demo" do
  include_context "rack app with fake deps"

  # The sample dates are fixed, so today has to be too.
  before { allow(Date).to receive(:today).and_return(Date.new(2026, 12, 21)) }

  describe "/demo notices" do
    let(:csrf) { csrf_token_for("/demo") }

    describe "GET /demo" do
      before { get "/demo" }

      it "renders the interactive demo page with plain-English copy, compact cards, and filter controls" do
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("<title>Events · SchoolBell</title>")
        expect(last_response.body).to include("Demo mode")
        expect(last_response.body).to include("<h2>Upcoming Events</h2>")
        expect(last_response.body).to include("Zone Athletics Carnival")
        expect(last_response.body).to include(%(badge badge-review">Double-check</span>))
        expect(last_response.body).to include("From newsletter")
        expect(last_response.body).to include("Skip remaining")
        expect(last_response.body).to include("Add to Calendar")
        expect(last_response.body).to include("Year 6")
        expect(last_response.body).not_to include("data-year-chip")
        expect(last_response.body).not_to include("My kids' years:")
        expect(last_response.body).not_to include("data-default-years")
        expect(last_response.body).to include('data-status-filter="upcoming" aria-pressed="true"')
        expect(last_response.body).to include('data-status-filter="pending" aria-pressed="false"')
        expect(last_response.body).to include('data-status-filter="approved" aria-pressed="false"')
        expect(last_response.body).to include('data-status-filter="skipped" aria-pressed="false"')
        expect(last_response.body).to include('data-status-filter="past" aria-pressed="false"')
        expect(last_response.body).to include("Show upcoming events")
        expect(last_response.body).not_to include("Select events")
        expect(last_response.body).not_to include("data-merge-fp")
        expect(last_response.body).not_to include("data-merge-select")
      end

      it "groups demo events under term-week dividers including the 2030 sample dates" do
        expect(last_response.status).to eq(200)
        dividers = Nokogiri::HTML5(last_response.body).css(".week-divider-label[role='separator']")
        expect(dividers.map { |label| label["aria-label"] })
          .to eq(["Term 4 · Week 2", "Term 4 · Week 1", "School Holidays", "Term 3 · Week 9", "Date TBC"])
      end

      it "shows For badges for the hardcoded demo children on demo events" do
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("For Mia")
        expect(last_response.body).to include("For Jack")
      end

      it "renders primary and secondary demo newsletter source chips (BL-027)" do
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include(%(class="newsletter-source-link is-primary"))
        expect(last_response.body).to include(%(href="/demo/newsletters#nl-demo-n-1"))
        expect(last_response.body).to include(%(class="newsletter-source-link is-secondary"))
        expect(last_response.body).to include(%(href="/demo/newsletters#nl-demo-n-2"))
      end

      it "associates every event edit drawer label with its input (BL-028 Step 6)" do
        expect(last_response.body).to include(%(<label for="notice-demo-1-title">Event name</label>))
        expect(last_response.body).to include(%(id="notice-demo-1-title"))
        expect(last_response.body).to include(%(<label for="notice-demo-1-deadline">Due date</label>))
        %w[start_date end_date start_time end_time location year_groups].each do |field|
          expect(last_response.body).to include(%(for="notice-demo-1-#{field}"))
          expect(last_response.body).to include(%(id="notice-demo-1-#{field}"))
        end
        expect(last_response.body).to include(%(for="notice-demo-2-title"))
        expect(last_response.body.scan(%(id="notice-demo-1-title")).size).to eq(1)
        expect(last_response.body.scan(%(id="notice-demo-2-title")).size).to eq(1)
      end

      it "does not serve sample_extracted.json directly from public/" do
        get "/sample_extracted.json"

        expect(last_response.status).not_to eq(200)
      end
    end

    describe "POST /demo/notices/:id/edit" do
      it "edits a demo notice via HTMX" do
        post_with_csrf(
          "/demo/notices/demo-1/edit",
          { "title" => "Updated Carnival", "start_date" => "2026-08-14", "all_day" => "1" },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Updated Carnival")
      end

      it "refuses a name or a date that the real page refuses" do
        { "title" => ["<b></b>", "Enter a name"],
          "start_date" => ["0026-08-14", "Enter dates between 2000 and 2099"] }.each do |field, (typed, message)|
          form = { "title" => "Carnival", "start_date" => "2026-08-14", field => typed }
          post_with_csrf("/demo/notices/demo-1/edit", form, csrf: csrf, htmx: true)
          expect([last_response.status, last_response.body]).to eq([422, message])
        end
      end

      it "scrubs invalid UTF-8 form values and array year_groups on edit without 500" do
        post_with_csrf(
          "/demo/notices/demo-1/edit",
          { "title" => invalid_utf8("Book\xFF Week", encoding: Encoding::BINARY),
            "start_date" => "2026-08-14", "year_groups" => ["Year 1", "Year 2"] },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Year 1")
        expect(last_response.body).to include("Year 2")
        expect(last_response.body).not_to include("[\"Year 1\"")
      end

      it "bounds oversized titles and comma-heavy year_groups on demo edit" do
        huge_title = "A" * 5000
        huge_year_groups = Array.new(200) { |i| "Year #{i}" }.join(",")

        post_with_csrf(
          "/demo/notices/demo-1/edit",
          {
            "title" => huge_title,
            "start_date" => "2026-08-14",
            "year_groups" => huge_year_groups
          },
          csrf: csrf, htmx: true
        )

        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("A" * 200)
        expect(last_response.body).not_to include("A" * 201)
        expect(last_response.body).to include("Year 0")
        expect(last_response.body).not_to include("Year 199")
      end
    end

    describe "POST /demo/notices/:id/approve" do
      it "refuses an event with no date, as the real page does" do
        post_with_csrf("/demo/notices/demo-6/approve", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to include("This event has no date. Edit it to add one first.", "Add to Calendar")
        expect(last_response.body).not_to include("Added (demo)")
      end

      it "approves demo notices via HTMX, keeping their For badges" do
        post_with_csrf("/demo/notices/demo-1/approve", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Added (demo)", "For Mia", "For Jack")

        post_with_csrf("/demo/notices/demo-2/approve", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Added (demo)")
      end
    end

    describe "POST /demo/notices/:id/skip and restore" do
      it "skips a demo notice via HTMX" do
        post_with_csrf("/demo/notices/demo-1/skip", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("status-skipped")
        expect(last_response.body).to include("Undo")
        # It has no calendar, so there is nothing to ask about (BL-044).
        expect(last_response.body).not_to include("Google Calendar", "Remove from Calendar")
        expect(last_response.body).not_to include("data-merge-fp")
        expect(last_response.body).not_to include("data-merge-select")
        expect(last_response.body).not_to include("data-merge-source-quote")
      end

      it "restores a demo notice via HTMX" do
        post_with_csrf("/demo/notices/demo-1/restore", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("status-pending")
        expect(last_response.body).to include("Add to Calendar")
      end
    end

    describe "POST /demo/notices/skip_remaining" do
      it "goes back to the sample when a card sends a state it can't have" do
        [{ "demo-7" => { title: "Changed", status: "deleted", sync_status: "unsynced" } },
         { "demo-7" => { title: "Changed", status: "approved", sync_status: "synced" } },
         { "demo-7" => "junk" }, "junk"].each do |demo|
          post_with_csrf("/demo/notices/demo-7/skip", { demo: demo }, csrf: csrf, htmx: true)
          expect(last_response.status).to eq(200)
          expect(last_response.body).to include("Year 6 Canberra excursion").and(include("status-skipped"))
        end
      end

      it "cleans what a card sends back, like any other form" do
        state = { title: "<script>x</script>Camp", location: "Hall\u202E", start_date: "2030-02-31", status: "pending",
                  sync_status: "unsynced" }
        post_with_csrf("/demo/notices/demo-7/skip", { demo: { "demo-7" => state } }, csrf: csrf, htmx: true)
        expect(last_response.body).to match(%r{skipped-title">[^<]*Camp</span>})
        expect(last_response.body).not_to include("<script")
        expect(last_response.body).not_to include("\u202E")
        expect(last_response.body).to include('name="demo[demo-7][start_date]" value=""')
      end

      it "drops the Double-check badge once a demo event is added, as the real page does" do
        edits = { title: "Book Fair", start_date: "2030-10-18" }
        post_with_csrf("/demo/notices/demo-4/edit", edits, csrf: csrf, htmx: true)
        expect(last_response.body).to include("Double-check</span>")
        post_with_csrf("/demo/notices/demo-4/approve", csrf: csrf, htmx: true)
        expect(last_response.body).not_to include("Double-check</span>")

        added = { "demo-4" => edits.merge(status: "approved", sync_status: "demo_synced") }
        post_with_csrf("/demo/notices/skip_remaining", { demo: added }, csrf: csrf, htmx: true)
        card = Nokogiri::HTML5(last_response.body).at_css("#notice-demo-4")
        expect(card["class"]).to include("status-approved")
        expect(card.text).not_to include("Double-check")
      end

      it "drops the Double-check badge once a demo routine is added, as the real page does" do
        choir = SchoolBell::DemoSampleData.demo_routines_template.find { |routine| routine[:title] =~ /Choir/ }
        edits = choir.slice(:title, :days_of_week)
        post_with_csrf("/demo/routines/#{choir[:id]}/edit", edits, csrf: csrf, htmx: true)
        expect(last_response.body).to include("Double-check</span>")
        post_with_csrf("/demo/routines/#{choir[:id]}/sync", csrf: csrf, htmx: true)
        expect(last_response.body).to include("Added (demo)")
        expect(last_response.body).not_to include("Double-check</span>")
      end

      it "leaves added and past demo events alone, like the real page" do
        post_with_csrf("/demo/notices/skip_remaining", csrf: csrf, htmx: true)

        statuses = last_response.body.scan(/<article id="notice-(demo-\d+)"\s+class="notice-card[^"]*status-(\w+)/).to_h
        before = SchoolBell::DemoSampleData.demo_events_template.to_h { |ev| [ev[:id], ev[:status]] }
        past = SchoolBell::DemoSampleData.demo_events_template.select { |ev| SchoolBell::ItemCounts.notice_past?(ev) }
        added = before.select { |_id, status| status == "approved" }.keys

        expect(statuses.size).to eq(before.size)
        expect(statuses.values_at(*added)).to eq(["approved"] * 2)
        expect(statuses.values_at(*past.map { |ev| ev[:id] })).to eq(["pending"])
        expect(statuses.values.count("skipped")).to eq(before.size - 3)
      end
    end
  end

  describe "/demo/routines" do
    let(:csrf) { csrf_token_for("/demo/routines") }

    describe "GET /demo/routines" do
      before { get "/demo/routines" }

      it "does not add the busy-form guard to the demo routine create form (#71)" do
        expect(last_response.status).to eq(200)
        expect(last_response.body).not_to include('data-busy-label="Saving…"')
      end

      it "renders the interactive demo routines page with term dates inferred from the newsletter" do
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("<title>Routines · SchoolBell</title>")
        expect(last_response.body).to include("Demo mode")
        expect(last_response.body).to include("data-routine-status-filter=\"active\"")
        expect(last_response.body).to include("Sports Days")
        expect(last_response.body).to include("Library Day")
        expect(last_response.body).to include("Term 4")
        expect(last_response.body).to include("14 Oct")
        expect(last_response.body).to include("19 Dec")
      end

      it "groups demo routines under the pinned Term 4 2030 divider" do
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include('data-term-divider="term-2030-4"')
        expect(last_response.body).to include("Term 4 · 2030")
        expect(last_response.body).to include("14 Oct – 19 Dec 2030")
        expect(last_response.body).to include('data-term-key="term-2030-4"')
      end

      it "highlights the demo routines divider as current inside Term 4 2030" do
        allow(Date).to receive(:today).and_return(Date.new(2030, 11, 4))

        get "/demo/routines"

        expect(last_response.status).to eq(200)
        expect(last_response.body)
          .to match(/class="week-divider is-current-week"[^>]*data-term-divider="term-2030-4"/)
      end

      it "shows For badges for the hardcoded demo children on demo routines" do
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("For Mia")
        expect(last_response.body).to include("For Jack")
      end

      it "renders the routines empty-filter state with illustration and reset button (BL-028)" do
        expect(last_response.body).to include("empty-illustration")
        expect(last_response.body).to include("No routines match your current filters.")
        expect(last_response.body).to include(%(data-routine-clear-filters>Show upcoming routines</button>))
      end

      it "renders demo newsletter source chips and the compact skipped-routine link (BL-027)" do
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include(%(class="newsletter-source-link is-primary"))
        expect(last_response.body).to include(%(href="/demo/newsletters#nl-demo-n-1"))
        expect(last_response.body).to include(%(class="newsletter-source-link is-secondary"))
        expect(last_response.body).to include(%(href="/demo/newsletters#nl-demo-n-2"))
        expect(last_response.body).to include(%(class="skipped-source-link"))
      end
    end

    describe "POST /demo/routines" do
      it "says that adding a routine needs a sign-in" do
        note = "Demo mode — sign in with Google to add your own routines."
        post_with_csrf("/demo/routines", { "title" => "Music" }, csrf: csrf)
        expect(last_response.status).to eq(302)
        follow_redirect!
        expect(last_response.body).to include(note)
        expect(get("/demo/routines").body).not_to include(note)
      end
    end

    it "offers Delete only on routines that aren't added, as the real page does" do
      page = get("/demo/routines").body
      expect(page).to include('action="/demo/routines/demo-r-1/delete"')
      expect(page).not_to include('action="/demo/routines/demo-r-2/delete"')

      post_with_csrf("/demo/routines/demo-r-1/sync", {}, csrf: csrf, htmx: true)
      expect(last_response.body).not_to include("/delete")
    end

    describe "POST /demo/routines/:id/skip" do
      it "skips demo routines via HTMX" do
        post_with_csrf("/demo/routines/demo-r-1/skip", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("notice-card-skipped")
        expect(last_response.body).to include("Undo")
        expect(last_response.body).to include('data-term-key="term-2030-4"', 'data-term-label="Term 4 · 2030"')

        post_with_csrf("/demo/routines/demo-r-4/skip", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("notice-card-skipped")
      end
    end

    describe "POST /demo/routines/:id/restore" do
      it "restores a demo routine via HTMX" do
        post_with_csrf("/demo/routines/demo-r-1/restore", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Add to Calendar")
      end
    end

    describe "POST /demo/routines/:id/edit" do
      it "edits a demo routine via HTMX" do
        post_with_csrf(
          "/demo/routines/demo-r-1/edit",
          { "title" => "Updated Sports Days", "days_of_week" => %w[MO WE], "reminder_time" => "07:15" },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Updated Sports Days")
        expect(last_response.body).to include("07:15")
      end
    end

    describe "POST /demo/routines/:id/delete" do
      it "deletes a demo routine via HTMX with an empty body" do
        post_with_csrf("/demo/routines/demo-r-1/delete", {}, csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to eq("")
      end

      it "redirects to /demo/routines on non-HTMX demo routine delete" do
        post_with_csrf("/demo/routines/demo-r-1/delete", {}, csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/demo/routines")
      end
    end
  end

  it "returns 404 for demo ids that aren't in the sample" do
    csrf = csrf_token_for("/demo")
    paths = ["notices/demo-999/approve", "routines/demo-r-999/sync",
             "newsletters/demo-n-999/rescan", "newsletters/demo-n-999/retry"]

    seen = paths.to_h do |path|
      post_with_csrf("/demo/#{path}", {}, csrf: csrf)
      [path, last_response.status]
    end

    expect(seen).to eq(paths.to_h { |path| [path, 404] })
  end

  describe "/demo/week" do
    # Not a let, which would keep the first of several pages.
    def page = Nokogiri::HTML5(last_response.body)

    def text(node) = node&.text.to_s.gsub(/[[:space:]]+/, " ").strip
    def ticked = [text(page.at_css("#week-ticked")), page.css("main form").size]

    # { heading => ["each row"] }, or the section's own words where it has no rows.
    def sections
      page.css("main .week-section").to_h do |section|
        rows = section.css("li").map { |row| text(row) }
        [text(section.at_css("h3")), rows.empty? ? text(section.at_css("p")) : rows]
      end
    end

    it "shows the same full sample week for Mia and Jack, whatever today's date is", :aggregate_failures do
      week = {
        "Today, Tuesday 15 Oct" => ["Choir rehearsal To review Jack",
                                    "Daily fruit and water bottle check To review Mia", "Sports Days To review Jack"],
        "Tomorrow, Wednesday 16 Oct" => ["Daily fruit and water bottle check To review Mia", "Library Day Mia"],
        "Thursday 17 Oct" => ["Stage 2 Zoo Excursion Mia Event on Thu 24 Oct Action due Mark done",
                              "Chess club Jack", "Daily fruit and water bottle check To review Mia"],
        "Friday 18 Oct" => ["Daily fruit and water bottle check To review Mia", "Sports Days To review Jack",
                            "Possible Book Fair Afternoon To review Everyone 2:00 PM School Hall"],
        "Monday 21 Oct" => ["Daily fruit and water bottle check To review Mia"]
      }
      zoo_tabs = %w[2026-12-21 2031-01-15].to_h do |day|
        allow(Date).to receive(:today).and_return(Date.iso8601(day))
        get "/demo/week"
        expect(sections).to eq(week), day
        [day, page.at_css("main li a[href$='-demo-2']")["href"]]
      end
      # The card is where Events puts it on the real date.
      expect(zoo_tabs).to eq("2026-12-21" => "/demo?tab=approved#notice-demo-2",
                             "2031-01-15" => "/demo?tab=past#notice-demo-2")

      expect(text(page.at_css(".demo-banner"))).to eq(
        "Demo mode — This is a sample week for Mia and Jack, as if today were Tuesday 15 October 2030. " \
        "Nothing is saved."
      )
      counts = page.css("main p a[href]").to_h { |link| [text(link), link["href"]] }
      expect(counts).to eq("2 events to review" => "/demo?tab=pending",
                           "3 routines to review" => "/demo/routines?tab=pending",
                           "2 more for other year groups" => "/demo")
      expect(page.at_css("textarea").text)
        .to include("Library Day (Mia)", "Stage 2 Zoo Excursion (Mia)", "4 items still to review aren't shown.")
      expect(page.css(".nav-link[aria-current]").map { |link| [text(link), link["href"]] })
        .to eq([["This week", "/demo/week"]])
      expect(page.at_css("title").text).to eq("This week · SchoolBell")
    end

    it "ticks the zoo note through the address alone, with an Undo link back, and saves nothing" do
      # Long after the note was due.
      allow(Date).to receive(:today).and_return(Date.new(2031, 1, 15))
      get "/demo/week"
      form = page.at_css("main form")
      expect([form["method"], form.css("input").map { |input| input["name"] }]).to eq(["get", ["done"]])

      %i[family_settings list_notices list_routines list_newsletters].each do |read|
        expect(deps[:repo]).not_to receive(read)
      end
      get form["action"], { "done" => form.at_css("input")["value"] }
      # The rate limiter keeps its counts there on every page.
      expect(mocks[:store].reject { |name, _| name.end_with?("rate_limits") }).to eq({})
      expect(ticked).to eq(["Marked Stage 2 Zoo Excursion done", 0])
      expect(text(page.at_css(".week-to-do-done"))).to eq("To-do Done")
      undo = page.at_css(".alert a")
      expect([text(undo), undo["aria-label"], undo["href"]])
        .to eq(["Undo", "Undo: Stage 2 Zoo Excursion", "/demo/week"])

      get undo["href"]
      expect(ticked).to eq(["", 1])
    end

    it "ignores a tick for anything that isn't a sample to-do" do
      asked = { "not a to-do" => "demo-4", "a routine" => "demo-r-2", "unknown" => "demo-999", "blank" => "",
                "a list" => ["demo-2"] }
      said = asked.transform_values do |done|
        get "/demo/week", { "done" => done }
        [last_response.status, *ticked]
      end
      expect(said).to eq(asked.transform_values { [200, "", 1] })
      expect(get("/demo/week/other").status).to eq(404)
    end
  end

  describe "/demo/newsletters" do
    let(:csrf) { csrf_token_for("/demo/newsletters") }

    it "renders the demo newsletters page via the shared partial with Option A rows and Source links" do
      get "/demo/newsletters"

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("<title>Newsletters · SchoolBell</title>")
      expect(last_response.body).to include("Demo mode")
      expect(last_response.body).to include("<h2>Newsletters</h2>")
      expect(last_response.body).to include("<h3>Add a Newsletter</h3>")
      expect(last_response.body).not_to include("<th>Action</th>")
      expect(last_response.body).to include('href="/demo/newsletters"')
      # BL-030: visible heading stripped, term/week survives sr-only.
      expect(last_response.body).to include("Newsletter 9th September")
      expect(last_response.body).to include('<span class="sr-only">, Term 3 Week 8</span>')
      expect(last_response.body).to include(">3 events</strong>")
      expect(last_response.body).to include(">3 routines</strong>")
      expect(last_response.body).not_to include("found-link")
      expect(last_response.body).to include("/demo?tab=")
      expect(last_response.body).to include("/demo/routines?tab=skipped")
      expect(last_response.body).to include(%(<span class="found-segment">2 to review</span>))
      expect(last_response.body).to include(%(<span class="found-segment">1 added</span>))
      expect(last_response.body).to include(%(<span class="found-segment">skipped</span>))
      expect(last_response.body).to include(">1 routine</strong>")
      expect(last_response.body).not_to include("0 routines")
      expect(last_response.body).to include("Couldn&#39;t read")
      expect(last_response.body).to include(%(class="btn btn-ghost btn-sm">Try Again</button>))
      expect(last_response.body).to include(%(class="btn btn-ghost btn-sm">Rescan</button>))
      expect(last_response.body).to include(%(class="btn btn-primary btn-sm">Find Events</button>))
      expect(last_response.body.scan(">Source</a>").size).to eq(6)
      expect(last_response.body).to match(/title="Rescanned 10 Sep,[^"]*· first scanned 9 Sep"/)
      expect(last_response.body).not_to include("sign in with Google to scan")
      expect(last_response.body).not_to include("data-busy-form")
      expect(last_response.body).not_to include("data-ingest-status")
    end

    it "renders expandable newsletter dropdowns with Events and Routines sub-sections (BL-027)" do
      get "/demo/newsletters"

      expect(last_response.status).to eq(200)
      body = last_response.body
      expect(body).to include(%(id="nl-demo-n-1"))
      expect(body).to include(%(data-newsletter-toggle="nl-items-demo-n-1"))
      expect(body).not_to include(%(role="button" tabindex="0"))
      expect(body).to include(%(<button type="button" class="nl-expand-pill"))
      expect(body).to include(%(<div id="nl-items-demo-n-1" class="nl-tray" hidden>))
      expect(body).to include("Events (3)")
      expect(body).to include("Routines (4)")
      expect(body).to include("/demo?tab=approved#notice-demo-2")
      expect(body).to include("/demo/routines?tab=synced#routine-demo-r-2")
      expect(body).to include("/demo/routines?tab=skipped#routine-demo-r-4")
      expect(body).to include("Also mentioned")
      expect(body.scan("nl-item is-not-counted").size).to eq(3)
      # BL-030: demo-n-1 pill counts grouped tray rows (7) vs primary Found (6);
      # demo-n-6's sole routine pill uses the singular label.
      demo_n1_card = body[/<article id="nl-demo-n-1".*?(?=<article id=|\z)/m]
      expect(demo_n1_card).to include(%(data-item-count="7"))
      expect(demo_n1_card).to include(%(<span class="nl-expand-label">7 items</span>))
      expect(demo_n1_card).to include(">3 events</strong>")
      expect(demo_n1_card).to include(">3 routines</strong>")
      demo_n6_card = body[/<article id="nl-demo-n-6".*?(?=<article id=|\z)/m]
      expect(demo_n6_card).to include(%(data-item-count="1"))
      expect(demo_n6_card).to include(%(<span class="nl-expand-label">1 item</span>))
    end

    it "shows the demo-mode notice only when demo_action=1" do
      get "/demo/newsletters?demo_action=1"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Demo mode — sign in with Google to scan your school's newsletters.")

      get "/demo/newsletters?demo_action=2"
      expect(last_response.status).to eq(200)
      expect(last_response.body).not_to include("sign in with Google to scan")
    end

    it "sends fetch, rescan and retry back to the demo newsletters with the sign-in note" do
      paths = ["fetch", "demo-n-1/rescan", "demo-n-4/retry"]

      seen = paths.to_h do |path|
        post_with_csrf("/demo/newsletters/#{path}", {}, csrf: csrf)
        [path, [last_response.status, last_response.headers["location"].to_s[%r{/demo.*}]]]
      end

      expect(seen).to eq(paths.to_h { |path| [path, [302, "/demo/newsletters?demo_action=1"]] })
    end
  end
end
