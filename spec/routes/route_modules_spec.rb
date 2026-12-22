# frozen_string_literal: true

require "spec_helper"
require_relative "../../app"
require_relative "../support/children_fixtures"

RSpec.describe "Shared route support modules" do
  it "includes shared modules explicitly in route handlers without sibling route inclusion" do
    expect(SchoolBell::AdminEventsHandlers.ancestors).to include(
      SchoolBell::AdminEventsMergeHandlers, SchoolBell::AdminEventsSettingsHandlers, SchoolBell::CalendarSyncAction,
      SchoolBell::RouteParams, SchoolBell::RouteResponses
    )
    expect(SchoolBell::AdminRoutinesHandlers.ancestors).to include(
      SchoolBell::CalendarSyncAction, SchoolBell::RouteParams, SchoolBell::RouteResponses
    )
    expect(SchoolBell::DemoHandlers.ancestors).to include(
      SchoolBell::RouteParams, SchoolBell::RouteResponses, SchoolBell::ViewHelpers
    )
    expect(SchoolBell::AdminNewslettersHandlers.ancestors).to include(
      SchoolBell::RouteResponses, SchoolBell::ViewHelpers
    )
    expect(SchoolBell::AdminEventsMergeHandlers.ancestors).to include(
      SchoolBell::RouteParams, SchoolBell::RouteResponses
    )
    expect(SchoolBell::AdminEventsSettingsHandlers.ancestors).to include(
      SchoolBell::RouteParams, SchoolBell::RouteResponses
    )
    expect(SchoolBell::AdminRoutinesHandlers.ancestors).not_to include(SchoolBell::AdminEventsHandlers)
    expect(SchoolBell::AdminEventsHandlers.ancestors).not_to include(SchoolBell::AdminRoutinesHandlers)
    expect(SchoolBell::AdminEventsHandlers.ancestors).not_to include(SchoolBell::AdminNewslettersHandlers)
    expect(SchoolBell::AdminRoutinesHandlers.const_defined?(:FINGERPRINT_REGEX, false)).to be(false)
  end

  it "pins the newsletters handler ingestion error list (#160)" do
    expected = [
      SchoolBell::Ingestion::UrlFetchError,
      SchoolBell::Ingestion::HtmlExtractionError,
      SchoolBell::QuotaErrors::QuotaError,
      SchoolBell::Extraction::ExtractionError,
      SchoolBell::Extraction::SanitizationError
    ]
    expect(SchoolBell::AdminNewslettersHandlers::INGESTION_ERRORS).to eq(expected)
  end
end

RSpec.describe SchoolBell::CalendarSyncAction do
  subject(:host) do
    Class.new do
      include SchoolBell::CalendarSyncAction

      attr_accessor :deps
    end.new
  end

  let(:repo) { double("repo", get_children: [TEST_CHILDREN[0]]) }
  let(:logger) { double("logger") }

  before do
    host.deps = { repo: repo, logger: logger }
  end

  it "passes a non-Hash record through unchanged when its year groups match no saved child" do
    record = Object.new
    record.define_singleton_method(:[]) { |key| key == :year_groups ? ["Year 5"] : nil }

    expect(host.send(:with_matching_children, record)).to be(record)
  end

  it "enriches a Hash record with matching children" do
    record = { title: "Assembly", year_groups: ["Year 3"] }

    expect(host.send(:with_matching_children, record)[:matching_children])
      .to eq([TEST_CHILDREN[0]])
  end

  it "treats a stale cal_event_id with String or Symbol detached status as not calendar-linked" do
    expect(host.send(:calendar_linked?, { cal_event_id: "evt-1", sync_status: "detached" })).to be(false)
    expect(host.send(:calendar_linked?, { cal_event_id: "evt-1", sync_status: :detached })).to be(false)
  end

  it "treats a present cal_event_id without detached status as calendar-linked" do
    expect(host.send(:calendar_linked?, { cal_event_id: "evt-1", sync_status: "synced" })).to be(true)
    expect(host.send(:calendar_linked?, { cal_event_id: "evt-1", sync_status: nil })).to be(true)
  end

  it "treats a blank cal_event_id as not calendar-linked" do
    expect(host.send(:calendar_linked?, { cal_event_id: "", sync_status: "synced" })).to be(false)
    expect(host.send(:calendar_linked?, { cal_event_id: "  ", sync_status: "synced" })).to be(false)
    expect(host.send(:calendar_linked?, { cal_event_id: nil, sync_status: "synced" })).to be(false)
  end

  it "logs a nil cal_event_id and re-raises when persisting a nil sync result fails" do
    record = { fingerprint: "fp-1" }
    expect(logger).to receive(:error).with(hash_including(
                                             event: "calendar_sync_persist_failed", fingerprint: "fp-1",
                                             cal_event_id: nil, error_class: "NoMethodError"
                                           ))

    expect { host.send(:persist_sync_result, record, nil, success_status: "approved") { |*_args| nil } }
      .to raise_error(NoMethodError)
  end
end
