# frozen_string_literal: true

require "simplecov"
SimpleCov.start do
  enable_coverage :branch
  minimum_coverage line: 95, branch: 95
  skip "/spec/"
end

ENV["RACK_ENV"] = "test"
ENV["GEMINI_MODEL"] ||= "gemini-3.5-flash-lite"
ENV["GEMINI_API_KEY"] ||= "test-gemini-api-key"
ENV["ALLOWED_EMAILS"] ||= "parent1@household.test,parent2@household.test"
ENV["TOKEN_ENCRYPTION_KEY"] ||= "MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY="
ENV["SESSION_SECRET"] ||= "a" * 64
ENV["GOOGLE_CLIENT_ID"] ||= "test-client-id.apps.googleusercontent.com"
ENV["GOOGLE_CLIENT_SECRET"] ||= "test-client-secret"
ENV["OAUTH_REDIRECT_URI"] ||= "http://localhost:8080/auth/callback"
ENV["FIRESTORE_PROJECT_ID"] ||= "schoolbell-test"
ENV["FIRESTORE_PREFIX"] ||= "test_"
ENV["CALENDAR_TIMEZONE"] ||= "Australia/Sydney"
ENV["DEFAULT_CALENDAR_ID"] ||= "primary"
ENV["MAX_DAILY_GEMINI_CALLS"] ||= "20"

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
  end

  config.shared_context_metadata_behavior = :apply_to_host_groups
  config.order = :random
  Kernel.srand config.seed
end
