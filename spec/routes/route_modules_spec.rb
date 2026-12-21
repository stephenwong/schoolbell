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
