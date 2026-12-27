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

  # An event with a reminder, one of each kind that can't be skipped, one ID that
  # isn't saved, and an event that wasn't ticked.
  def seed_unskippable
    seed(3, action_required: "Pay")
    repo.save_notice_reminder(id(3), event_id: "r1", date: soon, text: "Pay")
    seed(4, status: "approved")
    seed(5, start_date: (Date.today - 1).iso8601)
    seed(6, title: "Parish Mass")
    repo.save_hidden_words(["Mass"], [])
    seed(8)
  end

  it "skips only what is still to review, says what it left alone, and takes it back with Undo" do
    repo.save_default_year_groups(["Year 3"])
    seed(1, year_groups: ["Year 3"])
    seed(2, year_groups: ["Year 6"])
    seed_unskippable
    before = statuses

    bulk("skip", *(1..7).map { |number| id(number) }, id(1))
    expect(statuses).to eq(before.merge(1 => "skipped", 2 => "skipped"))
    expect(message_text).to eq(
      "Skipped 2 events. Kept 1 event with a reminder. Remove the reminder to skip it. " \
      "Left 4 events alone because they have passed or changed since you opened this page."
    )
    expect(offered_undo).to eq([1, 2])

    bulk("restore", id(1), id(2), skipped_at: undo_values["skipped_at"])
    expect(statuses).to eq(before)
    expect([message_text, offered_undo]).to eq(["Brought back 2 events.", nil])
  end

  it "leaves alone an event the page said has a reminder, though the reminder has gone since" do
    [1, 2, 3].each { |number| seed(number, action_required: "Pay") }
    repo.save_notice_reminder(id(3), event_id: "r1", date: soon, text: "Pay")
    bulk("skip", *(1..3).map { |number| id(number) }, with_reminder: [id(2), id(3)].join(","))
    expect(statuses).to eq(1 => "skipped", 2 => "pending", 3 => "pending")
    expect(message_text).to eq(
      "Skipped 1 event. Kept 1 event with a reminder. Remove the reminder to skip it. " \
      "Left 1 event alone because it has passed or changed since you opened this page."
    )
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
    (1..5).each { |number| seed(number) }
    allow(repo).to receive(:bulk_update_notice_sync).and_wrap_original do |original, *args, **options|
      repo.update_notice_sync(id(2), status: "skipped")
      repo.update_notice_sync(id(3), status: "approved")
      repo.merge_notice_into(id(4), id(5))
      original.call(*args, **options)
    end

    bulk("skip", *(1..4).map { |number| id(number) })
    expect(repo.list_notices.to_h { |notice| [notice[:title], notice[:status]] })
      .to eq("Event 1" => "skipped", "Event 2" => "skipped", "Event 3" => "approved", "Event 5" => "pending")
    expect(offered_undo).to eq([1])
    expect(message_text).to start_with("Skipped 1 event. Left 3 events alone")
    expect(last_response.body).not_to include("Event 4")

    allow(repo).to receive(:bulk_update_notice_sync).and_call_original
    bulk("skip", id(3))
    expect([message_text, offered_undo]).to eq(
      ["No events were skipped. Left 1 event alone because it has passed or changed since you opened this page.", nil]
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
