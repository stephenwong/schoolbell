# frozen_string_literal: true

require "spec_helper"
require "nokogiri"
require_relative "../../support/admin_events_context"

RSpec.describe "Skipping the events a parent ticked, and undoing it" do
  include_context "signed-in events page"

  let(:repo) { deps[:repo] }
  let(:soon) { (Date.today + 7).iso8601 }

  def id(number) = format("%064x", number)

  def seed(number, **) = seed_notice(id(number), title: "Event #{number}", start_date: soon, **)

  def bulk(action, *fingerprints, **sent)
    params = { "fingerprints" => fingerprints.join(","), **sent.transform_keys(&:to_s) }
    post_with_csrf("/notices/#{action}_selected", params, csrf: csrf, htmx: true)
    expect(last_response.status).to eq(200)
  end

  def statuses = repo.list_notices.to_h { |notice| [notice[:fingerprint].to_i(16), notice[:status]] }

  def message = Nokogiri::HTML(last_response.body).at_css("#notice-list [data-list-message]")

  def message_text = message.xpath("text()").text.gsub(/\s+/, " ").strip

  def undo_values = message.at_css("button[data-bulk-undo]")&.then { |button| JSON.parse(button["hx-vals"]) }

  def offered_undo
    undo_values["fingerprints"].split(",").map { |fingerprint| fingerprint.to_i(16) } if undo_values
  end

  def seed_with_reminder(number, **)
    seed(number, action_required: "Pay", **)
    repo.save_notice_reminder(id(number), event_id: "r1", date: soon, text: "Pay")
  end

  def linked = { status: "approved", cal_event_id: "cal-1", sync_status: "synced" }

  # What the page says its question counted: events with an entry, and with only a reminder.
  def asked(entries: [], reminders: [])
    { removing: ids(*entries, *reminders), removing_entries: ids(*entries) }
  end

  def ids(*numbers) = numbers.map { |number| id(number) }.join(",")

  # Two events in Google Calendar, one of each kind that can't be skipped, one ID
  # that isn't saved, and an event that wasn't ticked.
  def seed_unskippable
    seed_with_reminder(3)
    seed(4, **linked)
    seed(5, start_date: (Date.today - 1).iso8601)
    seed(6, title: "Parish Mass")
    repo.save_hidden_words(["Mass"], [])
    seed(8)
  end

  it "leaves alone what the parent wasn't asked to remove, says so, and takes the skip back with Undo" do
    repo.save_default_year_groups(["Year 3"])
    seed(1, year_groups: ["Year 3"])
    seed(2, year_groups: ["Year 6"])
    seed_unskippable
    seed(9)
    before = statuses

    # A page opened before BL-044 sends with_reminder instead of removing, and told
    # the parent that those would be kept. The reminder of 9 has gone since.
    bulk("skip", *[*1..7, 9, 1].map { |number| id(number) }, with_reminder: ids(3, 9))
    expect(statuses).to eq(before.merge(1 => "skipped", 2 => "skipped"))
    expect(message_text).to eq(
      "Skipped 2 events. Left 2 events alone because you weren't asked about removing them from Google Calendar. " \
      "Left 4 events alone because they have passed or changed since you opened this page."
    )
    expect(offered_undo).to eq([1, 2])

    bulk("restore", id(1), id(2), skipped_at: undo_values["skipped_at"])
    expect(statuses).to eq(before)
    expect([message_text, offered_undo]).to eq(["Brought back 2 events.", nil])
  end

  it "skips what the page said it would remove, and offers Undo only for the rest" do
    seed(1)
    seed(2, **linked)
    seed_with_reminder(3)
    seed(4, **linked, sync_status: "detached")
    seed(5) # Its entry has gone since the page was opened.
    seed(6, **linked, start_date: (Date.today - 1).iso8601)
    links = -> { repo.list_notices.map { |notice| notice.slice(:cal_event_id, :sync_status, :reminder_event_id) } }
    before = links.call

    expect(mocks[:oauth]).not_to receive(:refresh_access_token)
    bulk("skip", *(1..6).map { |number| id(number) }, **asked(entries: [2, 5, 6], reminders: [3]))
    expect(statuses).to eq({ 6 => "approved" }.merge((1..5).to_h { |number| [number, "skipped"] }))
    expect(message_text).to eq(
      "Skipped 5 events. Left 1 event alone because it has passed or changed since you opened this page. " \
      "Undo brings back the 3 events that weren't in Google Calendar."
    )
    expect(offered_undo).to eq([1, 4, 5])

    bulk("restore", *(1..5).map { |number| id(number) }, skipped_at: undo_values["skipped_at"])
    expect(statuses).to eq(1 => "pending", 2 => "skipped", 3 => "skipped", 4 => "pending", 5 => "pending",
                           6 => "approved")
    expect(links.call).to eq(before)

    bulk("skip", id(1), id(2), id(6), **asked(entries: [2]))
    expect(message_text).to start_with("Skipped 1 event. 1 event was already skipped. Left 1 event alone")
    seed(7, **linked)
    bulk("skip", id(7), **asked(entries: [7]))
    expect([message_text, offered_undo]).to eq(["Skipped 1 event.", nil])

    # The page still takes out 7, which was skipped before this. It wasn't asked about 2's entry.
    bulk("skip", id(2), id(7), **asked(entries: [7], reminders: [2]))
    expect(message_text).to eq("No events were skipped. 1 event was already skipped. " \
                               "Left 1 event alone because it has passed or changed since you opened this page.")
  end

  it "brings back only events that are seen, not in Google Calendar and not skipped again since" do
    now = Time.now.utc.floor(6)
    allow(Time).to receive(:now).and_return(now)
    seed(1, status: "skipped")
    seed(2, status: "skipped", cal_event_id: "cal-1", sync_status: "synced")
    seed(3, status: "approved")
    seed(4, title: "Parish Mass", status: "skipped")
    seed(5, status: "skipped")
    repo.save_hidden_words(["Mass"], [])
    allow(Time).to receive(:now).and_return(now + Rational(1, 1_000_000))
    %w[pending skipped].each { |status| repo.update_notice_sync(id(5), status: status) }
    before = statuses

    bulk("restore", *(1..6).map { |number| id(number) }, skipped_at: now.iso8601(6))
    expect(statuses).to eq(before.merge(1 => "pending"))
    expect(message_text).to eq(
      "Brought back 1 event. Left 5 events alone because they have changed since you skipped them."
    )
  end

  it "never offers to undo what the other parent did between the read and the save" do
    (1..6).each { |number| seed(number, action_required: "Pay") }
    seed_with_reminder(7)
    allow(repo).to receive(:bulk_update_notice_sync).and_wrap_original do |original, *args, **options|
      repo.update_notice_sync(id(2), status: "skipped")
      [3, 7].each { |number| repo.update_notice_sync(id(number), **linked) }
      repo.save_notice_reminder(id(6), event_id: "r1", date: soon, text: "Pay")
      repo.merge_notice_into(id(4), id(5))
      original.call(*args, **options)
    end

    # The question counted 7 for its reminder, so it didn't cover the entry added since.
    bulk("skip", *[1, 2, 3, 4, 6, 7].map { |number| id(number) }, **asked(reminders: [7]))
    expect(repo.list_notices.to_h { |notice| [notice[:title], notice[:status]] })
      .to eq("Event 1" => "skipped", "Event 2" => "skipped", "Event 3" => "approved", "Event 5" => "pending",
             "Event 6" => "pending", "Event 7" => "approved")
    expect(offered_undo).to eq([1])
    expect(message_text).to eq(
      "Skipped 1 event. Left 3 events alone because you weren't asked about removing them from Google Calendar. " \
      "Left 2 events alone because they have passed or changed since you opened this page."
    )
    expect(last_response.body).not_to include("Event 4")

    allow(repo).to receive(:bulk_update_notice_sync).and_call_original
    bulk("skip", id(3))
    expect([message_text, offered_undo]).to eq(
      ["No events were skipped. Left 1 event alone because you weren't asked about removing it from Google Calendar.",
       nil]
    )
  end

  # Firestore keeps microseconds. When an answer is lost, the save is read back.
  it "marks the save with a time that Firestore keeps exactly" do
    seed(1)
    expect(repo).to receive(:bulk_update_notice_sync).and_wrap_original do |original, *args, now:, **options|
      expect(now).to eq(now.floor(6))
      original.call(*args, now: now, **options)
    end
    bulk("skip", id(1))
  end

  it "refuses a list or a time it can't read, and changes nothing" do
    seed(1)
    seed(2, status: "skipped")
    empty = "Select at least one event first"
    unreadable = "These events can't be found. Refresh the page and try again."
    rows = {
      "nothing sent" => [{}, empty], "an empty list" => [{ "fingerprints" => "" }, empty],
      "one bad ID" => [{ "fingerprints" => "#{id(1)},bad" }, unreadable],
      "not text" => [{ "fingerprints" => [id(1)] }, unreadable]
    }

    %w[skip restore].each do |action|
      seen = rows.transform_values do |params, _|
        post_with_csrf("/notices/#{action}_selected", params, csrf: csrf, htmx: true)
        [last_response.status, last_response.body]
      end
      expect(seen).to eq(rows.transform_values { |_, text| [422, text] })
    end

    rows = { "a bad ID" => "bad", "not text" => [id(1)], "bad bytes" => "bad\xFF" }
    %w[removing removing_entries].each do |name|
      seen = rows.transform_values do |list|
        post_with_csrf("/notices/skip_selected", { "fingerprints" => id(1), name => list }, csrf: csrf, htmx: true)
        [last_response.status, last_response.body]
      end
      expect(seen).to eq(rows.transform_values { [422, unreadable] }), name
    end

    times = { "no time" => {}, "blank" => "", "not a time" => "yesterday", "not text" => ["x"], "bad bytes" => "\xFF" }
    seen = times.transform_values do |time|
      params = { "fingerprints" => id(2), "skipped_at" => time }.reject { |_, value| value == {} }
      post_with_csrf("/notices/restore_selected", params, csrf: csrf, htmx: true)
      [last_response.status, last_response.body]
    end
    expect(seen).to eq(times.transform_values { [422, unreadable] })
    expect(statuses).to eq(1 => "pending", 2 => "skipped")
  end

  it "goes back to the same page without htmx" do
    seed(1)
    seen = ["skip_selected", "restore_selected?all=1"].to_h do |path|
      sent = { "fingerprints" => id(1), "skipped_at" => repo.get_notice(id(1))[:updated_at].iso8601(6) }
      post_with_csrf("/notices/#{path}", sent, csrf: csrf)
      [path, [last_response.status, last_response.headers["location"], statuses]]
    end
    expect(seen).to eq("skip_selected" => [302, "/events", { 1 => "skipped" }],
                       "restore_selected?all=1" => [302, "/events?all=1", { 1 => "pending" }])
  end
end
