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

    it "normalizes allowed emails by stripping whitespace and downcasing" do
      normalized_gate = described_class.new(["  Parent1@Household.Test  "])
      expect(normalized_gate.allowed?(email: AuthTestHelpers::TEST_EMAIL, email_verified: true)).to be(true)
    end
  end

  describe "#allowed?" do
    it "returns true for an allowlisted verified email" do
      expect(gate.allowed?(email: AuthTestHelpers::TEST_EMAIL, email_verified: true)).to be(true)
      expect(gate.allowed?(email: "PARENT2@HOUSEHOLD.TEST", email_verified: true)).to be(true)
    end

    [false, nil, "true"].each do |bad_verified|
      it "returns false when email_verified is #{bad_verified.inspect}" do
        expect(gate.allowed?(email: AuthTestHelpers::TEST_EMAIL, email_verified: bad_verified)).to be(false)
      end
    end

    it "returns false for a non-allowlisted verified email" do
      expect(gate.allowed?(email: "stranger@other.test", email_verified: true)).to be(false)
    end

    [nil, "   "].each do |bad_email|
      it "returns false when email is #{bad_email.inspect}" do
        expect(gate.allowed?(email: bad_email, email_verified: true)).to be(false)
      end
    end

    it "evaluates Rack::Utils.secure_compare across EVERY entry without short-circuiting" do
      allow(Rack::Utils).to receive(:secure_compare).and_call_original

      expect(gate.allowed?(email: AuthTestHelpers::TEST_EMAIL, email_verified: true)).to be(true)
      expect(Rack::Utils).to have_received(:secure_compare).twice
    end
  end

  describe "#authorize!" do
    it "returns normalized email when allowed" do
      expect(gate.authorize!(email: " Parent1@Household.Test ", email_verified: true))
        .to eq(AuthTestHelpers::TEST_EMAIL)
    end

    it "raises UnauthorizedEmailError when email is not verified" do
      expect { gate.authorize!(email: AuthTestHelpers::TEST_EMAIL, email_verified: false) }
        .to raise_error(SchoolBell::Auth::UnauthorizedEmailError, /not verified/i)
    end

    it "raises UnauthorizedEmailError when email is not on allowlist" do
      expect { gate.authorize!(email: "stranger@other.test", email_verified: true) }
        .to raise_error(SchoolBell::Auth::UnauthorizedEmailError, /not allowlisted/i)
    end

    it "raises UnauthorizedEmailError when email is blank" do
      expect { gate.authorize!(email: "   ", email_verified: true) }
        .to raise_error(SchoolBell::Auth::UnauthorizedEmailError, /not allowlisted/i)
    end
  end
end
