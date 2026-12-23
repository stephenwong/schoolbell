# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/calendar/sync_service"

# The builders and SyncService write Google's field names by hand, and a wrong
# one is still valid JSON. The names below come from the Event schema in Google's
# v3 discovery document (revision 20261216). Copy new ones from there, never from
# our own code: https://www.googleapis.com/discovery/v1/apis/calendar/v3/rest
# What each one means: https://developers.google.com/workspace/calendar/api/v3/reference/events
RSpec.describe "Google Calendar event field names" do
  let(:known_fields) do
    {
      "event" => %w[
        anyoneCanAddSelf attachments attendees attendeesOmitted birthdayProperties colorId conferenceData created
        creator description end endTimeUnspecified etag eventLabelId eventType extendedProperties
        focusTimeProperties gadget guestsCanInviteOthers guestsCanModify guestsCanSeeOtherGuests hangoutLink
        htmlLink iCalUID id kind location locked organizer originalStartTime outOfOfficeProperties privateCopy
        recurrence recurringEventId reminders sequence source start status summary transparency updated
        visibility workingLocationProperties
      ],
      "event.start" => %w[date dateTime timeZone],
      "event.end" => %w[date dateTime timeZone],
      "event.reminders" => %w[overrides useDefault],
      "event.reminders.overrides" => %w[method minutes],
      "event.extendedProperties" => %w[private shared],
      "event.extendedProperties.private" => %w[fingerprint kind] # our own keys: Google allows any name here
    }
  end
  let(:sent) { [] }
  let(:sync_service) do
    SchoolBell::Calendar::SyncService.new(
      calendar_id: "shared-family@group.calendar.google.com",
      calendar_timezone: "Australia/Sydney",
      client: SchoolBell::Calendar::CalendarClient.new(access_token: "ya29.token")
    )
  end

  # Answering 409 to an insert makes SyncService patch as well, so adding a
  # record sends both kinds of body.
  before do
    stub_request(:any, %r{\Ahttps://www\.googleapis\.com/calendar/v3/}).to_return do |request|
      sent << JSON.parse(request.body) unless request.method == :get
      { status: request.method == :post ? 409 : 200, body: "{}" }
    end
  end

  # An object with no list above raises KeyError, so a new one cannot go unchecked.
  def unknown_fields(value, path = "event")
    case value
    when Array then value.flat_map { |item| unknown_fields(item, path) }
    when Hash
      value.flat_map do |name, child|
        field = "#{path}.#{name}"
        known_fields.fetch(path).include?(name) ? unknown_fields(child, field) : [field]
      end
    else []
    end
  end

  it "sends only known names for events" do
    all_day = { title: "Pupil Free Day", start_date: "2026-10-12", all_day: true, location: "School Hall" }
    sync_service.sync_event(all_day)
    sync_service.sync_event(all_day.merge(all_day: false, start_time: "09:00"))
    sync_service.sync_event(all_day.merge(cal_event_id: "evt-1")) # already in the calendar, so patch only

    expect(sent.size).to eq(5)
    expect(unknown_fields(sent).uniq).to eq([])
  end

  it "sends only known names for routines" do
    sync_service.sync_routine(title: "Library Day", days_of_week: ["WE"], start_date: "2026-05-06")

    expect(sent.size).to eq(2)
    expect(unknown_fields(sent).uniq).to eq([])
  end
end
