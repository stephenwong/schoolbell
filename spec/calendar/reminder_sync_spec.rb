# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/calendar/sync_service"

RSpec.describe SchoolBell::Calendar::SyncService, "to-do reminders" do
  let(:client) { instance_double(SchoolBell::Calendar::CalendarClient) }
  let(:service) do
    described_class.new(calendar_id: "family@group.calendar.google.com",
                        calendar_timezone: "Australia/Sydney", client: client)
  end
  let(:record) do
    { fingerprint: "a" * 64, title: "Medical forms due", start_date: "2026-09-18", action_required: "Return them",
      matching_children: [{ name: "Mia", year_group: "Year 3" }] }
  end
  let(:error) { SchoolBell::Calendar::CalendarClient::Error }

  def stamped(id, kind, summary: "Due: Medical forms due (Mia)")
    private_properties = { "fingerprint" => "a" * 64, "kind" => kind }.compact
    { "id" => id, "summary" => summary, "start" => { "date" => "2026-09-18" },
      "extendedProperties" => { "private" => private_properties } }
  end

  it "adds an all-day entry on the due date, alerting at 9pm the night before" do
    sent = nil
    allow(client).to receive(:list_events).and_return({ "items" => [] })
    allow(client).to receive(:insert_event) { |_, event| (sent = event).slice("id") }

    result = service.add_reminder(record.merge(deadline: "2026-09-15"))

    expect(result[:cal_event_id]).to eq(sent["id"])
    expect(sent).to include(
      "summary" => "Due: Medical forms due (Mia)", "transparency" => "transparent",
      "reminders" => { "useDefault" => false, "overrides" => [{ "method" => "popup", "minutes" => 180 }] },
      "extendedProperties" => { "private" => { "fingerprint" => "a" * 64, "kind" => "reminder" } }
    )
    expect(sent.values_at("start", "end").map { |time| time["date"] }).to eq(%w[2026-09-15 2026-09-16])
    expect(sent["description"]).to include("Return them")
  end

  it "takes over only an entry stamped as this event's reminder" do
    items = [stamped("event", "event"), stamped("no-kind", nil), stamped("typed", nil).except("extendedProperties"),
             stamped("mine", "reminder")]
    allow(client).to receive(:list_events).and_return({ "items" => items })
    allow(client).to receive(:patch_event) { |_, id, _| { "id" => id } }

    expect(service.add_reminder(record)[:cal_event_id]).to eq("mine")

    allow(client).to receive(:list_events).and_return({ "items" => items[0..2] })
    expect(client).to receive(:insert_event).and_return({ "id" => "new" })
    expect(service.add_reminder(record)[:cal_event_id]).to eq("new")
  end

  it "adds it again when an update finds it deleted" do
    allow(client).to receive(:list_events).and_return({ "items" => [] })
    allow(client).to receive(:patch_event).and_raise(error.new("gone", status_code: 404))
    expect(client).to receive(:insert_event).and_return({ "id" => "again" })

    expect(service.update_reminder(record.merge(reminder_event_id: "old"))[:cal_event_id]).to eq("again")
  end

  it "removes an entry, counting a missing one as removed only if the calendar opens" do
    expect(client).to receive(:delete_event).with(anything, "r1")
    service.remove_reminder("r1")

    allow(client).to receive(:delete_event).and_raise(error.new("gone", status_code: 410))
    allow(client).to receive(:list_events).and_return({ "items" => [] })
    expect { service.remove_reminder("r1") }.not_to raise_error

    allow(client).to receive(:list_events).and_raise(error.new("no calendar", status_code: 404))
    expect { service.remove_reminder("r1") }.to raise_error(SchoolBell::Calendar::SyncError)
  end

  it "doesn't let an event pick up its own reminder" do
    renamed = { fingerprint: "a" * 64, title: "Due: Medical forms due", start_date: "2026-09-18" }
    allow(client).to receive(:list_events)
      .and_return({ "items" => [stamped("r1", "reminder", summary: "Due: Medical forms due")] })
    expect(client).to receive(:insert_event).and_return({ "id" => "event" })

    expect(service.sync_event(renamed)[:cal_event_id]).to eq("event")
  end

  describe "to arrange care" do
    let(:care) do
      { date: "2027-06-11", title: "Arrange care: Pupil Free Day, Fri 11 June (Mia)", remind_on: "2027-05-28" }
    end

    it "adds a short entry at 7:30pm on the evening it was given, with one alert" do
      sent = nil
      allow(client).to receive(:list_events).and_return({ "items" => [] })
      allow(client).to receive(:insert_event) { |_, event| (sent = event).slice("id") }

      expect(service.add_care_reminder(care)[:cal_event_id]).to eq(sent["id"])
      expect(sent).to include(
        "summary" => "Arrange care: Pupil Free Day, Fri 11 June (Mia)", "transparency" => "transparent",
        "reminders" => { "useDefault" => false, "overrides" => [{ "method" => "popup", "minutes" => 0 }] }
      )
      expect(sent.values_at("start", "end").map { |time| time.values_at("dateTime", "timeZone") }).to eq(
        [["2027-05-28T19:30:00", "Australia/Sydney"], ["2027-05-28T19:45:00", "Australia/Sydney"]]
      )
      expect(sent.dig("extendedProperties", "private", "kind")).to eq("care_reminder")
    end

    it "takes over only its own entry for that day" do
      stamp = nil
      allow(client).to receive(:insert_event).and_return({ "id" => "new" })
      allow(client).to receive(:patch_event) { |_, id, _| { "id" => id } }
      ids = %w[care_reminder reminder].map do |kind|
        allow(client).to receive(:list_events) do |_, **options|
          stamp = options[:private_extended_property].delete_prefix("fingerprint=")
          { "items" => [stamped("saved", kind).merge(
            "extendedProperties" => { "private" => { "fingerprint" => stamp, "kind" => kind } }
          )] }
        end
        service.add_care_reminder(care)[:cal_event_id]
      end
      other_day = stamp.dup
      service.add_care_reminder(care.merge(date: "2027-06-14"))

      expect(ids).to eq(%w[saved new])
      expect(stamp).not_to eq(other_day)
    end
  end
end
