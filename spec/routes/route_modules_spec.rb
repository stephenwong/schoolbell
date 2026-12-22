# frozen_string_literal: true

require "spec_helper"
require_relative "../../app"

RSpec.describe "Shared route support modules" do
  it "includes shared modules explicitly in route handlers without sibling route inclusion" do
    expect(SchoolBell::AdminEventsHandlers.ancestors).to include(
      SchoolBell::AdminEventsMergeHandlers, SchoolBell::CalendarSyncAction,
      SchoolBell::RouteParams, SchoolBell::RouteResponses
    )
    expect(SchoolBell::AdminRoutinesHandlers.ancestors).to include(
      SchoolBell::CalendarSyncAction, SchoolBell::RouteParams, SchoolBell::RouteResponses
    )
    expect(SchoolBell::DemoHandlers.ancestors).to include(SchoolBell::RouteParams)
    expect(SchoolBell::AdminEventsMergeHandlers.ancestors).to include(
      SchoolBell::RouteParams, SchoolBell::RouteResponses
    )
    expect(SchoolBell::AdminRoutinesHandlers.ancestors).not_to include(SchoolBell::AdminEventsHandlers)
    expect(SchoolBell::AdminEventsHandlers.ancestors).not_to include(SchoolBell::AdminRoutinesHandlers)
    expect(SchoolBell::AdminEventsHandlers.ancestors).not_to include(SchoolBell::AdminNewslettersHandlers)
    expect(SchoolBell::AdminRoutinesHandlers.const_defined?(:FINGERPRINT_REGEX, false)).to be(false)
  end
end

RSpec.describe SchoolBell::CalendarSyncAction do
  subject(:host) do
    Class.new do
      include SchoolBell::CalendarSyncAction

      attr_accessor :deps
    end.new
  end

  let(:repo) { double("repo", get_children: [{ name: "Mia", year_group: "Year 3" }]) }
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
      .to eq([{ name: "Mia", year_group: "Year 3" }])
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
