# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/auth/allowlist_gate"
require_relative "../support/auth_test_helpers"

RSpec.describe SchoolBell::Auth::AllowlistGate do
  include AuthTestHelpers

  let(:allowed_emails) { AuthTestHelpers::TEST_ALLOWED_EMAILS }
  let(:gate) { described_class.new(allowed_emails) }

  describe "UnauthorizedEmailError" do
    it "is a direct StandardError subclass, critically not an OAuthError" do
      expect(SchoolBell::Auth::UnauthorizedEmailError).to be < StandardError
      expect(SchoolBell::Auth::UnauthorizedEmailError.ancestors)
        .not_to include(SchoolBell::Auth::OAuthError)
    end
  end

  describe "#initialize" do
    it "raises ArgumentError when allowed_emails is empty" do
      expect { described_class.new([]) }.to raise_error(ArgumentError, /allowed_emails/i)
    end
  end

  describe "#authorize!" do
    it "lets an allowlisted, verified address in, however it is typed" do
      untidy = described_class.new(["  Parent1@Household.Test  "])
      email = AuthTestHelpers::TEST_EMAIL
      results = {
        "exact" => gate.authorize!(email: email, email_verified: true),
        "upper case" => gate.authorize!(email: "PARENT2@HOUSEHOLD.TEST", email_verified: true),
        "spaces" => gate.authorize!(email: " Parent1@Household.Test ", email_verified: true),
        "untidy allowlist entry" => untidy.authorize!(email: email, email_verified: true)
      }

      expect(results).to eq("exact" => email, "upper case" => "parent2@household.test", "spaces" => email,
                            "untidy allowlist entry" => email)
    end

    it "refuses everyone else" do
      email = AuthTestHelpers::TEST_EMAIL
      cases = {
        "verified false" => [email, false, "Email is not verified"],
        "verified nil" => [email, nil, "Email is not verified"],
        "verified as text" => [email, "true", "Email is not verified"],
        "a stranger" => ["stranger@other.test", true, "Email is not allowlisted"],
        "no address" => [nil, true, "Email is not allowlisted"],
        "blank address" => ["   ", true, "Email is not allowlisted"]
      }

      results = cases.transform_values do |(address, verified, _)|
        gate.authorize!(email: address, email_verified: verified)
      rescue SchoolBell::Auth::UnauthorizedEmailError => e
        e.message
      end

      expect(results).to eq(cases.transform_values(&:last))
    end

    it "evaluates Rack::Utils.secure_compare across EVERY entry without short-circuiting" do
      allow(Rack::Utils).to receive(:secure_compare).and_call_original

      gate.authorize!(email: AuthTestHelpers::TEST_EMAIL, email_verified: true)

      expect(Rack::Utils).to have_received(:secure_compare).twice
    end
  end
end
