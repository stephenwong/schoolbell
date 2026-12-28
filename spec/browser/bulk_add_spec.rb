# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

# BL-005: adding the ticked events to Google Calendar, one request at a time.
RSpec.describe "Adding several events" do
  include_context "with a real browser"

  let(:added) { { sync_status: "synced", cal_event_id: "cal-1" } }
  let(:sent_to_google) { [] }
  # What Google does with an event, by title, when it isn't simply added.
  let(:google) { {} }
  # What comes back for an event, by title, in place of the app's own reply.
  let(:replies) { {} }

  before do
    stub_refresh_access_token(mocks[:oauth])
    allow(mocks[:sync_service]).to receive(:sync_event) do |notice|
      sent_to_google << notice[:title]
      google.fetch(notice[:title], -> { added }).call
    end
    app = BrowserHarness.current_app
    BrowserHarness.current_app = lambda do |env|
      reply = replies["Event #{env["PATH_INFO"][%r{\A/notices/(\d)\d{63}/approve\z}, 1]}"]
      reply ? reply.call(env) : app.call(env)
    end
    sign_in
    viewport(:desktop)
  end

  # Event 1 is the latest, so it is first on the page.
  def seed_events(count)
    mocks[:store].clear
    deps[:repo].finish_guide("sub-parent-1")
    1.upto(count) do |number|
      seed_notice(number.to_s * 64, title: "Event #{number}", start_date: (Date.today + 30 - number).iso8601)
    end
  end

  def select_all(path = "/events")
    page.visit path
    start_merging
    page.click_button("Select all")
  end

  def card(number) = page.find("#notice-#{number.to_s * 64}")
  def ticked = page.all("[data-merge-select]:checked", visible: :all).map { |box| box["aria-label"][/\d/].to_i }
  def focused?(selector) = page.evaluate_script("document.activeElement.matches(#{selector.to_json})")
  def progress?(text) = page.has_css?("[data-bulk-progress][role=status]", exact_text: text)
  def result?(text) = page.has_css?("[data-bulk-result]:focus", text: text)
  def switched_off = page.evaluate_script("Array.from(document.querySelectorAll('[inert]'), (el) => el.className)")
  def refuse = -> { raise SchoolBell::Calendar::SyncError.new("bad date", status_code: 400) }
  def hold(&) = -> { wait_without_the_lock(&) }

  it "adds them one at a time, then takes the parent to each one that still has a problem" do
    busy = ->(text) { ->(_env) { [503, { "content-type" => "text/plain" }, [text]] } }
    seed_events(8)
    replies["Event 6"] = busy["Too busy"]
    google.merge!("Event 3" => refuse, "Event 4" => hold { added })
    viewport(:phone)
    select_all
    hold_enter_on("[data-bulk-add]")

    expect(progress?("Adding 4 of 8")).to be(true)
    expect(focused?("[data-bulk-stop]")).to be(true)
    expect(switched_off).to contain_exactly("toolbar", "notice-list", "merge-bar-controls")
    expect(sent_to_google).to eq(["Event 1", "Event 2", "Event 3", "Event 4"])
    expect(page.has_no_css?("[data-bulk-add], [data-merge-cancel]")).to be(true)
    look_at("bulk-adding")

    held_replies << true
    expect(result?("Added 6 events. 2 couldn't be added.")).to be(true)
    expect(clear_of_the_bar?).to be(true)
    expect(switched_off).to eq([])
    expect(page.has_no_css?("[data-bulk-run]")).to be(true)
    expect(ticked).to eq([3, 6])
    expect(page.has_button?("Add 2", disabled: false) && page.has_button?("Skip 2", disabled: false)).to be(true)
    expect(deps[:repo].list_notices.map { |notice| notice[:status] }.tally).to eq("approved" => 6, "pending" => 2)
    look_at("bulk-partial-failure")

    # The card may be out of sight by the time the button is pressed.
    page.find("[data-status-filter=approved]").click
    page.fill_in("Search events", with: "Event 5")
    expect(page.has_css?(".notice-card", count: 1)).to be(true)
    page.click_button("Show why")
    expect(page.has_css?("#notice-#{"3" * 64} .alert:focus", text: "Google Calendar rejected this event")).to be(true)
    expect(clear_of_the_bar?).to be(true)

    # Dealing with one leaves the other's reason where it is.
    google.clear
    add_singly(3)
    expect(page.has_css?("#notice-#{"3" * 64}.status-approved", visible: :all)).to be(true)
    expect(card(6).has_css?(".alert", text: "Too busy", count: 1)).to be(true)
    page.click_button("Show why")
    expect(page.has_css?("#notice-#{"6" * 64} .alert:focus", text: "Too busy")).to be(true)
    # Each new reason takes the place of the last one. The search took the tick off.
    page.find("[aria-label='Select Event 6']").check
    { "Still too busy" => -> { page.click_button("Add 1") }, "Busy again" => -> { add_singly(6) } }.each do |text, add|
      replies["Event 6"] = busy[text]
      add.call
      expect(card(6).has_css?(".alert", text: text)).to be(true)
      expect(card(6).has_css?(".alert", count: 1)).to be(true), text
    end
    # It stays through a success on another card.
    allow(mocks[:sync_service]).to receive(:remove_entry)
    page.accept_confirm do
      page.execute_script("document.querySelector('#notice-#{"1" * 64} [hx-post$=\"/skip\"]').click()")
    end
    expect(page.has_css?("#notice-#{"1" * 64}.status-skipped", visible: :all)).to be(true)
    expect(card(6).has_css?(".alert", text: "Busy again")).to be(true)
    replies.clear
    add_singly(6)
    expect(page.has_css?("#notice-#{"6" * 64}.status-approved", visible: :all)).to be(true)
    page.click_button("Show why")
    expect(page.has_no_button?("Show why")).to be(true)
    expect(focused?("[data-bulk-result]")).to be(true)
  end

  def add_singly(number) = card(number).click_button("Add to Calendar")

  it "carries on after some failures and stops after others, with the reason on the card" do
    text = ->(status, body) { { reply: ->(_env) { [status, { "content-type" => "text/html" }, [body]] } } }
    down = -> { raise SchoolBell::Calendar::SyncError, "down" }
    lost = ->(env) { env["rack.hijack"].call.close || [500, {}, []] }
    on_card = "document.getElementById('notice-#{"2" * 64}')"
    unsure = "Something went wrong. Refresh the page to see if this event was added."
    carries_on = ->(reason) { ["Added 2 events. 1 couldn't be added.", reason, [2]] }
    stops = ->(reason) { ["Added 1 event. 1 couldn't be added. Stopped with 1 not tried yet.", reason, [2, 3]] }
    cases = {
      "refused by Google" => [{ google: refuse }, carries_on["rejected this event"]],
      "Google is down" => [{ google: down }, carries_on["Could not sync"]],
      "Google is down, and the other parent has added it since" =>
        [{ google: down, meanwhile: { status: "approved" } }, carries_on["Could not sync"]],
      "Google sign-in expired" =>
        [{ google: -> { raise SchoolBell::Auth::InvalidGrantError } }, stops["Reconnect Google Calendar"]],
      "added by the other parent, then deleted from Google" => [
        { google: -> { { sync_status: "detached" } },
          meanwhile: { status: "approved", sync_status: "synced", cal_event_id: "cal-2" } },
        carries_on["Add back to Calendar"]
      ],
      "not found" => [text[404, "Notice not found"], carries_on["Notice not found"]],
      "error page" => [text[503, "<!DOCTYPE html><p>Down</p>"], carries_on["Action failed (HTTP 503)"]],
      "signed out" => [text[401, "Your sign-in has expired."], stops["Sign in again"]],
      "page out of date" => [text[403, "This page is out of date."], stops["This page is out of date."]],
      "too many at once" => [text[429, "Too Many Requests"], stops["Too Many Requests"]],
      "connection lost" => [{ reply: lost }, stops["Network error"]],
      "an error inside htmx" => [{ script: break_htmx(before_swap: true) }, carries_on[unsure]],
      "an error after the swap" => [{ script: break_htmx(before_swap: false) }, carries_on[unsure]],
      "nothing sent" => [
        { script: "#{on_card}.addEventListener('htmx:beforeRequest', (event) => event.preventDefault())" },
        carries_on[unsure]
      ],
      "gone from the page" => [{ script: "document.addEventListener('htmx:afterSwap', () => #{on_card}?.remove())" },
                               ["Added 2 events. 1 couldn't be added.", nil, []]],
      "an error in our own code" => [
        { script: "window.htmx.ajax = () => { throw new Error('broken'); }" },
        ["No events were added. Stopped with 3 not tried yet.", nil, [1, 2, 3]]
      ]
    }
    outcomes = cases.to_h do |name, (setup, (_says, reason))|
      seed_events(3)
      google.replace({ "Event 2" => setup[:google] }.compact)
      replies.replace({ "Event 2" => setup[:reply] }.compact)
      select_all
      page.execute_script(setup[:script]) if setup[:script]
      deps[:repo].update_notice_sync("2" * 64, **setup[:meanwhile]) if setup[:meanwhile]
      page.click_button("Add 3")
      says = page.find("[data-bulk-result]:focus").text.delete_suffix("Show why").strip
      alert = page.first("#notice-#{"2" * 64} .alert", minimum: 0, wait: 0)&.text
      still_ticked = ticked
      [name, [says, alert&.include?(reason.to_s) ? reason : alert, still_ticked, switched_off, shown_by_show_why]]
    end
    expect(outcomes).to eq(cases.transform_values do |_setup, expected|
      [*expected, [], ("notice-#{"2" * 64}" if expected[1])]
    end)
  end

  # The card that Show why goes to, if the message has that button.
  def shown_by_show_why
    return unless page.has_button?("Show why", wait: 0)

    page.click_button("Show why")
    page.evaluate_script("document.activeElement.closest('.notice-card')?.id")
  end

  # The first breaks as htmx reads the reply. The second breaks once the new card is in place.
  def break_htmx(before_swap:)
    <<~JS
      window.addEventListener("error", (event) => event.preventDefault());
      document.addEventListener("htmx:beforeRequest", ({ detail }) => {
        if (!detail.pathInfo.requestPath.includes("#{"2" * 64}")) return;
        const button = detail.elt;
        const read = detail.xhr.getAllResponseHeaders.bind(detail.xhr);
        detail.xhr.getAllResponseHeaders = () => {
          if (#{before_swap} || !button.isConnected) throw new Error("broken");
          return read();
        };
      });
    JS
  end

  it "leaves out an event already being added, stops when asked, and can go on from there" do
    seed_events(4)
    replies["Event 1"] = lambda do |_env|
      wait_without_the_lock { [404, { "content-type" => "text/html" }, ["Notice not found"]] }
    end
    google["Event 2"] = hold { added }
    page.visit "/events?tab=pending"
    card(1).click_button("Add to Calendar")
    start_merging
    page.click_button("Select all")
    page.click_button("Add 3")
    expect(progress?("Adding 1 of 3")).to be(true)
    page.click_button("Stop")
    expect(progress?("Adding 1 of 3, then stopping")).to be(true)

    held_replies << true << true
    expect(result?("Added 1 event. Stopped with 2 not tried yet.")).to be(true)
    expect(page.has_no_button?("Show why", wait: 0)).to be(true)
    expect(card(1).has_text?("Notice not found")).to be(true)
    expect(ticked).to eq([1, 3, 4])

    # Trying the others leaves this one's reason where it is.
    page.find("[aria-label='Select Event 1']").uncheck
    page.click_button("Add 2")
    expect(result?("Added 2 events.")).to be(true)
    expect(card(1).has_text?("Notice not found")).to be(true)

    replies.clear
    start_merging("Event 1")
    page.click_button("Add 1")
    expect(result?("Added 1 event.")).to be(true)
    expect(page.has_css?("[data-bulk-result]", count: 1)).to be(true)
    expect(page.has_no_css?("[data-merge-bar], .notice-card, [data-bulk-error]")).to be(true)
    expect(sent_to_google).to eq(["Event 2", "Event 3", "Event 4", "Event 1"])
  end

  it "asks once about unsaved typing, and before leaving the page while it is adding" do
    seed_events(3)
    google["Event 1"] = hold { added }
    page.visit "/events"
    [1, 2, 3].each do |number|
      card(number).click_button("Edit")
      card(number).fill_in("title", with: "Renamed #{number}")
    end
    start_merging("Event 1", "Event 2")
    page.dismiss_confirm("You haven't saved your changes. Carry on without them?") { page.click_button("Add 2") }
    expect(switched_off).to eq([])
    expect(card(1).has_field?("title", with: "Renamed 1")).to be(true)
    expect(page.has_button?("Add 2", disabled: false)).to be(true)

    page.accept_confirm { page.click_button("Add 2") }
    expect(progress?("Adding 1 of 2")).to be(true)
    page.dismiss_confirm { page.click_link("Routines") }
    page.execute_script("window.dispatchEvent(new Event('pageshow'))")
    expect(switched_off).to contain_exactly("toolbar", "notice-list", "merge-bar-controls")

    held_replies << true
    expect(result?("Added 2 events.")).to be(true)
    expect(sent_to_google).to eq(["Event 1", "Event 2"])
    expect(card(3).has_field?("title", with: "Renamed 3")).to be(true)
    page.click_link("Routines")
    expect(page.has_css?("h2", text: "Routines")).to be(true)
  end

  def clear_of_the_bar?
    page.evaluate_script(<<~JS)
      (() => { const box = document.activeElement.getBoundingClientRect();
               return box.top >= 0 && box.bottom <= document.querySelector("[data-merge-bar]").getBoundingClientRect().top; })()
    JS
  end

  def look_at(name)
    %i[desktop tablet phone].each do |size|
      viewport(size)
      screenshot("#{name}-#{size}")
      expect(layout_problems).to eq([])
      expect(axe_violations).to eq([]) unless size == :tablet
    end
  end
end
