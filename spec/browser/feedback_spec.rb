# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "What the page says after a button is pressed" do
  include_context "with a real browser"

  before do
    12.times do |index|
      seed_notice(format("%064x", index), title: "Event #{index}", start_date: (Date.today + 20 - index).iso8601)
    end
    deps[:repo].finish_guide("sub-parent-1")
    sign_in
    viewport(:phone)
  end

  let(:low_card) { "#notice-#{format("%064x", 9)}" }

  def in_view?(selector)
    page.evaluate_script(<<~JS)
      (() => { const box = document.querySelector(#{selector.to_json}).getBoundingClientRect();
               return box.top >= 0 && box.bottom <= window.innerHeight; })()
    JS
  end

  def sign_out_elsewhere = deps[:repo].revoke_sessions!("sub-parent-1", now: Time.now + 5)

  describe "when a button fails" do
    it "puts the message on that card, where the parent is looking" do
      page.visit "/events"
      allow(deps[:repo]).to receive(:get_notice).and_return(nil)
      page.find(low_card).click_button("Skip")
      expect(page.has_css?("#{low_card} [data-htmx-error][role=alert]", text: "Notice not found")).to be(true)
      expect(in_view?("[data-htmx-error]")).to be(true)
    end

    it "puts the message above the list when another tab has hidden the card meanwhile" do
      page.visit "/events"
      allow(deps[:repo]).to receive(:get_notice) { wait_without_the_lock { nil } }
      page.find(low_card).click_button("Skip")
      page.find("[data-status-filter=approved]").click
      held_replies << true
      expect(page.has_css?("#notice-list > [data-htmx-error]", text: "Notice not found")).to be(true)
      expect(in_view?("[data-htmx-error]")).to be(true)
    end

    it "scrolls to a message about the whole list" do
      page.visit "/events"
      allow(deps[:repo]).to receive(:list_notices).and_raise(StandardError, "down")
      page.execute_script("window.scrollTo(0, document.body.scrollHeight)")
      page.execute_script("document.querySelector('[data-skip-remaining]').click()")
      expect(page.has_css?("#notice-list > [data-htmx-error]")).to be(true)
      expect(in_view?("[data-htmx-error]")).to be(true)
    end

    it "offers a way to sign in again once the sign-in has expired" do
      page.visit "/events"
      sign_out_elsewhere
      page.execute_script(<<~JS) # the button is at the very bottom of the screen
        const skip = document.querySelector("#{low_card} .notice-quick-actions [hx-post$='/skip']");
        skip.scrollIntoView({ block: "end" });
        skip.click();
      JS
      message = page.find("#{low_card} [data-htmx-error]")
      expect(message.text).to include("Your sign-in has expired")
      expect(message.has_link?("Sign in again", href: "/auth/login")).to be(true)
      expect(in_view?("[data-htmx-error] a")).to be(true)
    end

    it "offers the same after a form that loads a new page" do
      page.visit "/newsletters"
      sign_out_elsewhere
      page.fill_in("url", with: "https://school.example.edu.au/enews?nid=1")
      page.click_button("Find Events")
      expect(page.has_text?("Your sign-in has expired")).to be(true)
      expect(page.has_link?("Sign in again", href: "/auth/login")).to be(true)
    end
  end

  it "shows that Clean up duplicates is working" do
    page.visit "/events"
    page.execute_script("document.addEventListener('submit', (event) => event.preventDefault())")
    start_merging("Event 9")
    page.find("summary", text: "Actions").click
    page.click_button("Clean up duplicates")
    expect(page.has_button?("Checking…", disabled: true)).to be(true)
    expect(page.has_css?("[data-toolbar-actions][open]")).to be(true)
    look = page.evaluate_script("(({ opacity, cursor }) => [opacity, cursor])(getComputedStyle(" \
                                "document.querySelector('.toolbar-menu-item.is-busy')))")
    expect(look).to eq(["0.9", "wait"])

    # Nothing can be typed that would be thrown away when it finishes.
    # Nor can ticked events be added, because the new page would cut that short.
    expect(page.has_button?("Add 1")).to be(true)
    reachable = lambda do
      ["#{low_card} [data-edit-toggle]", "[data-bulk-add]"].select do |button|
        page.evaluate_script("(() => { const button = document.querySelector(#{button.to_json}); button.focus(); " \
                             "return document.activeElement === button; })()")
      end
    end
    expect(reachable.call).to eq([])
    page.execute_script("window.dispatchEvent(new Event('pageshow'))")
    expect(reachable.call.size).to eq(2)
    page.find(low_card).click_button("Edit")
    expect(page.find(low_card).has_field?("title")).to be(true)
  end

  it "lets the parent correct a link after stopping the scan" do
    allow(mocks[:url_fetcher]).to receive(:fetch_with_final_url) do
      wait_without_the_lock { raise SchoolBell::Ingestion::UrlFetchError, "too slow" }
    end
    page.visit "/newsletters"
    page.fill_in("url", with: "https://school.example.edu.au/wrong")
    page.execute_script(<<~JS)
      document.querySelector("[data-busy-scan]").requestSubmit();
      setTimeout(() => window.stop(), 100);
    JS
    expect(page.has_button?("Find Events", disabled: false)).to be(true)
    expect(page.has_css?("[data-ingest-status]", visible: :hidden)).to be(true)
  end

  it "keeps Save Routine out of reach when the parent searches while it is saving" do
    seed_routine("a" * 64, title: "Band", year_groups: [])
    allow(deps[:repo]).to receive(:create_routine).and_wrap_original do |original, *args|
      BrowserHarness::APP_LOCK.unlock
      sleep 1
      BrowserHarness::APP_LOCK.lock
      original.call(*args)
    end
    page.visit "/routines"
    page.click_button("+ Add Routine")
    page.fill_in("title", with: "Library Day", match: :first)
    page.find("#routine-new-day-TU").check
    page.execute_script(<<~JS)
      const save = document.querySelector("#add-routine-drawer button[type=submit]");
      const box = document.querySelector("[data-search-box]");
      save.click();
      setTimeout(() => { box.value = "band"; box.dispatchEvent(new Event("change")); }, 100);
      setTimeout(() => { sessionStorage.duringSave = [save.disabled, location.search].join(" "); save.click(); }, 250);
    JS
    expect(page.has_css?("#routine-list, [data-routine-list]", text: "Library Day")).to be(true)
    expect(page.evaluate_script("sessionStorage.duringSave")).to eq("true ?q=band&tab=active")
    expect(deps[:repo].list_routines.map { |routine| routine[:title] }).to contain_exactly("Band", "Library Day")
  end

  it "asks about only the events that Clear skipped will delete" do
    deps[:repo].save_children([{ name: "Mia", year_group: "Year 3" }])
    seed_notice("a" * 64, title: "Old fair", start_date: (Date.today + 3).iso8601, status: "skipped")
    seed_notice("b" * 64, title: "In Google", start_date: (Date.today + 3).iso8601,
                          status: "skipped", sync_status: "synced", cal_event_id: "cal-1")
    seed_notice("c" * 64, title: "Year 6 Camp", start_date: (Date.today + 3).iso8601,
                          status: "skipped", year_groups: ["Year 6"])
    page.visit "/events"
    # A second child, added in another tab, brings the camp into the family's years.
    deps[:repo].save_children([{ name: "Mia", year_group: "Year 3" }, { name: "Jack", year_group: "Year 6" }])
    page.find("summary", text: "Actions").click
    question = page.accept_confirm { page.click_button("Clear skipped") }
    expect(question).to eq("Permanently delete all 1 skipped event?")
    expect(page.has_text?("Cleared 1 skipped event. Calendar-linked skipped events were kept.")).to be(true)
    expect(deps[:repo].list_notices.map { |notice| notice[:title] }).to include("In Google", "Year 6 Camp")

    page.visit "/events"
    expect(page.has_css?("[data-count=skipped]", exact_text: "2")).to be(true)
  end

  it "doesn't offer Clear skipped when every skipped event is still in Google Calendar" do
    seed_notice("b" * 64, title: "In Google", start_date: (Date.today + 3).iso8601,
                          status: "skipped", sync_status: "synced", cal_event_id: "cal-1")
    page.visit "/events"
    page.find("summary", text: "Actions").click
    expect(page.has_button?("Skip remaining")).to be(true)
    expect(page.has_no_button?("Clear skipped", wait: 0)).to be(true)
  end

  it "gives Hide skipped a name that says what it will do, and nothing that contradicts it" do
    seed_notice("a" * 64, title: "Old fair", start_date: (Date.today - 3).iso8601, status: "skipped")
    page.visit "/events?tab=past"
    page.click_button("Hide skipped")
    expect(page.find_button("Show skipped")["aria-pressed"]).to be_nil
  end

  it "offers the default tab only when that would show something else" do
    deps[:repo].list_notices.each do |notice|
      deps[:repo].update_notice_sync(notice[:fingerprint], status: "skipped")
    end
    page.visit "/events"
    expect(page.has_text?("No events match your current filters.")).to be(true)
    expect(page.has_no_button?("Show upcoming events", wait: 0)).to be(true)
    page.find("[data-status-filter=past]").click
    page.click_button("Show upcoming events")
    expect(page.has_css?("[data-status-filter=upcoming][aria-pressed=true]")).to be(true)

    seed_routine("a" * 64, title: "Library Day", year_groups: [], status: "skipped")
    page.visit "/routines"
    expect(page.has_no_button?("Show upcoming routines", wait: 0)).to be(true)
    page.find("[data-routine-status-filter=synced]").click
    page.click_button("Show upcoming routines")
    expect(page.has_css?("[data-routine-status-filter=active][aria-pressed=true]")).to be(true)
  end

  it "keeps the weekday message in view on a small phone" do
    page.current_window.resize_to(375, 667)
    page.visit "/routines"
    page.find("summary, button", text: "Add Routine", match: :first).click
    page.fill_in("title", with: "Library Day", match: :first)
    page.click_button("Save Routine")
    expect(page.has_css?("[data-routine-weekday-error]", text: "Select at least one weekday")).to be(true)
    expect(in_view?("[data-routine-weekday-error]")).to be(true)
    expect(page.has_button?("Save Routine", disabled: false)).to be(true)
  end

  it "doesn't tick a day when Save Routine is pressed twice" do
    page.visit "/routines"
    page.click_button("+ Add Routine")
    page.fill_in("title", with: "Library Day", match: :first)
    spot = page.evaluate_script(<<~JS)
      (() => { const save = document.querySelector("#add-routine-drawer button[type=submit]");
               save.scrollIntoView({ block: "center" });
               const box = save.getBoundingClientRect();
               return { x: box.x + box.width / 2, y: box.y + box.height / 2 }; })()
    JS
    2.times { page.driver.browser.mouse.click(**spot.transform_keys(&:to_sym)) }
    expect(page.has_css?("[data-routine-weekday-error]")).to be(true)
    expect(page.has_no_checked_field?("days_of_week[]", wait: 0)).to be(true)
  end
end
