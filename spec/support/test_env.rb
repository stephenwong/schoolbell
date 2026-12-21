# frozen_string_literal: true

require "base64"

TEST_ENV = {
  "RACK_ENV" => "test",
  "GEMINI_MODEL" => "gemini-3.5-flash-lite",
  "GEMINI_API_KEY" => "test-gemini-api-key",
  "ALLOWED_EMAILS" => "parent1@household.test,parent2@household.test",
  "TOKEN_ENCRYPTION_KEY" => Base64.strict_encode64("0123456789abcdef" * 2),
  "SESSION_SECRET" => "a" * 64,
  "GOOGLE_CLIENT_ID" => "test-client-id.apps.googleusercontent.com",
  "GOOGLE_CLIENT_SECRET" => "test-client-secret",
  "OAUTH_REDIRECT_URI" => "http://localhost:8080/auth/callback",
  "FIRESTORE_PROJECT_ID" => "schoolbell-test",
  "FIRESTORE_PREFIX" => "test_",
  "CALENDAR_TIMEZONE" => "Australia/Sydney",
  "DEFAULT_CALENDAR_ID" => "primary",
  "MAX_DAILY_GEMINI_CALLS" => "20"
}.freeze
