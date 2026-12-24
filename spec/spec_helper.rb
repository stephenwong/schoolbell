# frozen_string_literal: true

require "simplecov"
SimpleCov.start do
  enable_coverage :branch
  # CI runs the browser and emulator specs on their own, and each covers only part of lib.
  minimum_coverage line: 95, branch: 95 unless ENV["SKIP_COVERAGE_MINIMUM"] == "1"
  skip "/spec/"
end

require_relative "support/test_env"
require_relative "../lib/rest_http_session"

# A terminal that has loaded .env.example must not change what is tested.
TEST_ENV.each { |key, value| ENV[key] = value }

require "rspec"
require "rack/test"
require "webmock/rspec"

WebMock.disable_net_connect!(allow_localhost: true)

RSpec.configure do |config|
  config.expect_with :rspec do |expectations|
    expectations.include_chain_clauses_in_custom_matcher_descriptions = true
  end

  config.mock_with :rspec do |mocks|
    mocks.verify_partial_doubles = true
    mocks.verify_doubled_constant_names = true
  end

  config.shared_context_metadata_behavior = :apply_to_host_groups
  config.order = :random
  Kernel.srand config.seed

  config.around do |example|
    original_tz = ENV.fetch("TZ", nil)
    example.run
  ensure
    original_tz ? ENV["TZ"] = original_tz : ENV.delete("TZ")
    # Thread-local REST sessions (BL-022) must not leak across examples.
    SchoolBell::RestHttpSession.clear_prefix!("schoolbell_http_")
  end
end
