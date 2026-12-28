# frozen_string_literal: true

require "spec_helper"
require "nokogiri"
require_relative "../support/fake_deps"

# BL-044: Skip and Remove from Calendar take an item's entry out of Google
# Calendar, along with the reminder for a to-do.
RSpec.describe "Removing an event or routine from Google Calendar" do
  include_context "rack app with fake deps"

  let(:id) { "a" * 64 }
  let(:repo) { deps[:repo] }
  let(:calendar) { mocks[:sync_service] }
  let(:called) { [] }
  let(:asked) { { "remove_entry" => "1" } }

  before do
    sign_in_via_callback(mocks[:oauth])
    csrf
    stub_refresh_access_token(mocks[:oauth])
    google
    seed
  end

  # Each block runs while Google is answering, and can raise what it answers.
  def google(reminder: -> {}, entry: -> {})
    { remove_reminder: reminder, remove_entry: entry }.each do |call, answer|
      allow(calendar).to receive(call) do |event_id|
        called << event_id
        answer.call
        nil
      end
    end
  end

  def refuse(status_code) = -> { raise SchoolBell::Calendar::SyncError.new("no", status_code: status_code) }

  # An added event with a reminder, and an added routine, unless told otherwise.
  def seed(reminder: true, **link)
    mocks[:store].slice("test_notices", "test_routines").each_value(&:clear)
    called.clear
    link = { cal_event_id: "cal-1", sync_status: "synced" }.merge(link)
    seed_notice(id, title: "Zoo <b>Trip</b>", start_date: (Date.today + 9).iso8601, action_required: true,
                    status: "approved", **link)
    repo.save_notice_reminder(id, event_id: "r1", date: Date.today.iso8601, text: "Pay") if reminder
    seed_routine(id, title: "Library Day", status: "synced", **link)
  end

  def press(action, params = asked, kind: "notices", htmx: true)
    post_with_csrf("/#{kind}/#{id}/#{action}", params, csrf: csrf, htmx: htmx)
  end

  def event = repo.get_notice(id)
  def routine = repo.get_routine(id)
  def links = event.values_at(:cal_event_id, :reminder_event_id)
  def card = Nokogiri::HTML(last_response.body).at_css("article")
  def message = card.at_css(".notice-alert span")&.text
  def buttons = card.css("button, a.btn").map { |button| button.text.strip }

  it "says what is left when Google fails, with a button for it" do
    entry = "Remove from Calendar"
    reminder = "Remove reminder"
    saved = ->(left, button) { "Saved, but #{left} still in Google Calendar. Use #{button} to try again." }
    expired = " Google Calendar authorization expired. Please reconnect."
    reconnect = "Reconnect Google Calendar"
    rows = {
      "nothing fails" => [{}, 200, nil, %w[Undo Delete], [nil, nil]],
      "the reminder fails" =>
        [{ reminder: refuse(500) }, 502, saved["the reminder is", reminder], ["Undo", reminder], [nil, "r1"]],
      "the entry fails" =>
        [{ entry: refuse(400) }, 502, saved["the entry is", entry], [entry, "Undo"], ["cal-1", nil]],
      "both fail" =>
        [{ reminder: refuse(500), entry: refuse(nil) }, 502, saved["the entry and the reminder are", entry],
         [entry, "Undo"], %w[cal-1 r1]],
      "the sign-in has expired" =>
        [{ reminder: refuse(401), entry: refuse(401) }, 401, saved["the entry and the reminder are", entry] + expired,
         [entry, "Undo", reconnect], %w[cal-1 r1]],
      "the sign-in expires after the reminder" =>
        [{ entry: refuse(401) }, 401, saved["the entry is", entry] + expired, [entry, "Undo", reconnect],
         ["cal-1", nil]]
    }

    seen = rows.transform_values do |answers, *|
      seed
      google(**answers)
      press("skip")
      expect([event[:status], called]).to eq(["skipped", %w[r1 cal-1]])
      [last_response.status, message, buttons, links]
    end

    expect(seen).to eq(rows.transform_values { |row| row.drop(1) })
  end

  it "logs a failure, and says when the sign-in fails before Google is asked" do
    allow(deps[:logger]).to receive(:warn)
    google(entry: refuse(503))
    press("skip")
    expect(deps[:logger]).to have_received(:warn).with(hash_including(event: "calendar_sync_failed", status_code: 503))

    allow(mocks[:oauth]).to receive(:refresh_access_token).and_raise(SchoolBell::Auth::InvalidGrantError, "expired")
    press("calendar_remove")
    expect([last_response.status, message]).to match([401, a_string_starting_with("The entry is still in Google")])
    press("calendar_remove", htmx: false)
    expect(last_response.headers["location"]).to end_with("/auth/login?reconsent=1")
  end

  it "removes a routine's entry too, and tries again from the skipped card" do
    google(entry: refuse(500))
    press("skip", kind: "routines")
    expect([last_response.status, buttons]).to eq([502, ["Remove from Calendar", "Undo"]])
    expect(routine).to include(status: "skipped", cal_event_id: "cal-1")

    google
    press("calendar_remove", kind: "routines")
    expect([last_response.status, message, buttons]).to eq([200, nil, ["Undo"]])
    expect(routine).to include(status: "skipped", cal_event_id: nil, sync_status: "unsynced")
  end

  it "removes the entry and the reminder of an event skipped before, and says if only one went" do
    repo.update_notice_sync(id, status: "skipped")
    google(reminder: refuse(500))
    press("calendar_remove")
    expect([last_response.status, message, buttons, links]).to eq(
      [502, "The reminder is still in Google Calendar. Use Remove reminder to try again.",
       ["Undo", "Remove reminder"], [nil, "r1"]]
    )
  end

  it "asks by naming the item, only where there is an entry to remove" do
    question = -> { card.at_css("[data-remove-question]")&.[]("data-remove-question") }
    seen = %w[notices routines].to_h do |kind|
      cards = { "in the calendar" => {}, "back in To review" => { status: "pending", sync_status: "unsynced" },
                "deleted there" => { sync_status: "detached" },
                "not added" => { cal_event_id: nil, sync_status: "unsynced" } }
      [kind, cards.transform_values do |link|
        seed(reminder: false, **link)
        get "/#{kind == "notices" ? "events" : "routines"}?all=1"
        question.call
      end]
    end
    ending = "from Google Calendar for everyone who shares it? Anything typed there by hand is lost."
    none = { "deleted there" => nil, "not added" => nil }
    asks = lambda do |title|
      ["in the calendar", "back in To review"].to_h { |name| [name, "Skip “#{title}” and remove it #{ending}"] }
    end
    expect(seen).to eq("notices" => { **asks["Zoo <b>Trip</b>"], **none },
                       "routines" => { **asks["Library Day"], **none })

    seed
    google(entry: refuse(500), reminder: refuse(500))
    press("skip")
    expect(question.call).to eq("Remove “Zoo <b>Trip</b>” and its reminder #{ending}")
  end

  it "changes nothing when an old page skips an item that is now in the calendar" do
    before = [event, routine]
    %w[notices routines].each do |kind|
      press("skip", {}, kind: kind)
      expect([last_response.status, card.at_css(".alert-info").text.strip, card.at_css(".alert-danger")]).to match(
        [200, a_string_including("wasn't skipped"), nil]
      )
      expect(card.at_css("[data-remove-question]").text.strip).to eq("Skip")
    end
    expect([[event, routine], called]).to eq([before, []])
  end

  it "leaves an entry that the other parent adds just before the skip is saved" do
    seed(reminder: false, cal_event_id: nil, sync_status: "unsynced")
    { "notices" => :update_notice_sync, "routines" => :update_routine_sync }.each do |kind, save|
      allow(repo).to receive(save).and_wrap_original do |original, *args, **options|
        original.call(id, cal_event_id: "cal-2", sync_status: "synced")
        original.call(*args, **options)
      end
      press("skip", {}, kind: kind)
      expect([last_response.status, message, buttons]).to match(
        [200, a_string_including("just added"), ["Remove from Calendar", "Undo"]]
      )
    end
    expect([event, routine, called]).to match([include(status: "skipped", cal_event_id: "cal-2"),
                                               include(status: "skipped", cal_event_id: "cal-2"), []])
  end

  it "leaves the entry when the other parent brings the event back first" do
    google(reminder: -> { repo.bring_back_notice(id) && refuse(500).call })
    press("skip")
    expect([last_response.status, message, called]).to match([200, a_string_including("brought back"), ["r1"]])
    expect([event[:status], links]).to eq(["pending", %w[cal-1 r1]])

    seed
    allow(repo).to receive(:update_notice_sync).and_wrap_original do |save, *args, **options|
      save.call(*args, **options).tap { repo.bring_back_notice(id) }
    end
    press("skip")
    expect([last_response.status, message, called]).to match([200, a_string_including("brought back"), []])
    expect([event[:status], links]).to eq(["pending", %w[cal-1 r1]])
  end

  it "never says that something is still there once Google has removed it" do
    edit = -> { repo.update_notice_fields(id, location: "Zoo") }
    undo = -> { repo.bring_back_notice(id) }
    add_back = -> { undo.call && repo.update_notice_sync(id, status: "approved", sync_status: "synced") }
    reminder_gone = "The reminder was removed, but the event was changed at the same moment. " \
                    "Press Remove reminder to clear it here, then add it again if you still need it."
    rows = {
      "edited during a skip" => ["skip", { reminder: edit }, nil, [nil, nil]],
      "edited during a tick" => ["to_do_done", { reminder: edit }, nil, ["cal-1", nil]],
      "edited during Remove reminder" => ["reminder_remove", { reminder: edit }, reminder_gone, %w[cal-1 r1]],
      "Undo while the reminder is removed" =>
        ["skip", { reminder: undo },
         "This event was brought back just now, so its entry was left in Google Calendar. #{reminder_gone}",
         %w[cal-1 r1]],
      "added back while the entry is removed" =>
        ["skip", { entry: add_back },
         "This event was added back just as its entry was removed. Press Update Calendar to check it.",
         ["cal-1", nil]]
    }
    seen = rows.transform_values do |action, answers, *|
      seed
      google(**answers)
      press(action)
      [last_response.status, message, links]
    end
    expect(seen).to eq(rows.transform_values { |row| [200, *row.drop(2)] })
    expect(buttons).to include("Update Calendar")
  end

  it "clears the link when the other parent presses Undo while the entry is being removed" do
    seed(reminder: false)
    google(entry: -> { repo.bring_back_notice(id) })
    press("skip")
    expect([last_response.status, message, event[:status], links]).to eq([200, nil, "pending", [nil, nil]])
  end

  it "does nothing for Remove from Calendar unless the item is skipped, linked and the parent was asked" do
    skipped = -> { [repo.update_notice_sync(id, status: "skipped"), repo.update_routine_sync(id, status: "skipped")] }
    refresh = lambda do |kind|
      "This #{kind} is still in Google Calendar. Refresh the page, then press Remove from Calendar."
    end
    cases = {
      "brought back" => [-> { seed }, asked, ->(_) {}],
      "deleted in the calendar" => [-> { seed(sync_status: "detached") && skipped.call }, asked, ->(_) {}],
      "not asked, as on a page opened before BL-044" => [-> { seed && skipped.call }, {}, refresh]
    }
    cases.each do |name, (set_up, params, note)|
      set_up.call
      before = [event, routine]
      { "notices" => "event", "routines" => "routine" }.each do |path, kind|
        press("calendar_remove", params, kind: path)
        expect([last_response.status, message, card.at_css(".alert-danger")]).to eq([200, note[kind], nil]), name
      end
      expect([[event, routine], called]).to eq([before, []]), name
    end
  end

  # Undo and a merge can put an event back in To review while its entry is still there.
  it "says how many events Skip remaining has just left in Google Calendar, after any that it kept" do
    day = (Date.today + 9).iso8601
    advice = "still in Google Calendar. Use Remove from Calendar in the Skipped tab to take"
    one = "1 of the events just skipped is #{advice} it out."
    kept = "Kept 1 event with a reminder. Remove the reminder to skip it."
    rows = {
      "none" => [%w[c], [], nil],
      "one" => [%w[b c], %w[b], one],
      "two" => [%w[b c d], %w[b c], "2 of the events just skipped are #{advice} them out."],
      "one, and one kept" => [%w[b c e], %w[b e], "#{kept} #{one}"]
    }
    seen = rows.transform_values do |digits, linked, _|
      seed(status: "skipped", cal_event_id: "older")
      digits.each do |digit|
        link = linked.include?(digit) ? { cal_event_id: "cal-#{digit}", sync_status: "synced" } : {}
        seed_notice(digit * 64, title: "Fair #{digit}", start_date: day, action_required: true,
                                **link)
      end
      repo.save_notice_reminder("e" * 64, event_id: "r1", date: day, text: "Pay") if digits.include?("e")
      post_with_csrf("/notices/skip_remaining", csrf: csrf, htmx: true)
      expect(digits.to_h { |digit| [digit, repo.get_notice(digit * 64)[:status]] })
        .to eq(digits.to_h { |digit| [digit, digit == "e" ? "pending" : "skipped"] })
      [digits, linked, Nokogiri::HTML(last_response.body).at_css("[data-list-message]")&.text&.strip]
    end
    expect([seen, called]).to eq([rows, []])
  end

  # The bar skips the ticked events first, then presses Remove reminder on each card.
  it "keeps the reminder of an event brought back before the bar's run reaches it" do
    sent = { "skipped_only" => "1" }
    repo.bring_back_notice(id)
    press("reminder_remove", sent)
    seen = { "brought back before" => [last_response.status, message, called.dup, links] }

    repo.update_notice_sync(id, status: "skipped")
    reads = 0
    allow(repo).to receive(:get_notice).and_wrap_original do |read, *args|
      reads += 1
      repo.bring_back_notice(id) if reads == 2
      read.call(*args)
    end
    press("reminder_remove", sent)
    seen["brought back after the first read"] = [last_response.status, message, called.dup, links]

    repo.update_notice_sync(id, status: "skipped")
    press("reminder_remove", sent)
    seen["still skipped"] = [last_response.status, message, called.dup, links]
    expect(seen).to eq("brought back before" => [200, nil, [], %w[cal-1 r1]],
                       "brought back after the first read" => [200, nil, [], %w[cal-1 r1]],
                       "still skipped" => [200, nil, ["r1"], ["cal-1", nil]])
  end

  it "never removes the event's own entry for a tick" do
    google(reminder: refuse(500))
    press("to_do_done")
    expect([last_response.status, message, called]).to eq(
      [502, "Saved, but the reminder is still in Google Calendar. Use Remove reminder to try again.", ["r1"]]
    )
    google
    press("reminder_remove")
    expect([message, links]).to eq([nil, ["cal-1", nil]])
  end
end
