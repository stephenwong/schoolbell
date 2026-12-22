# frozen_string_literal: true

RSpec.shared_context "view helpers" do
  subject(:helper) do
    Class.new do
      include SchoolBell::ViewHelpers

      attr_accessor :request
    end.new
  end

  around do |example|
    original_tz = ENV.fetch("TZ", nil)
    ENV["TZ"] = "Australia/Sydney"
    example.run
  ensure
    original_tz ? ENV["TZ"] = original_tz : ENV.delete("TZ")
  end
end
