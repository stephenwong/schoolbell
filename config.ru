# frozen_string_literal: true

require_relative "lib/boot_timing"
SchoolBell::BootTiming.started_at = SchoolBell::BootTiming.now
require_relative "app"
SchoolBell::BootTiming.required_at = SchoolBell::BootTiming.now

run SchoolBell::App.rack_app
