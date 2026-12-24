# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/calendar/text_cleaner"

RSpec.describe SchoolBell::Calendar::TextCleaner do
  it "strips a link and closes the gap (#87)" do
    expect(described_class.clean("See evil.test/phish now")).to eq("See now")
  end
end
