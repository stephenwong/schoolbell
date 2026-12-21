# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/auth/allowlist_gate"

RSpec.describe SchoolBell::Auth::AllowlistGate do
  let(:allowed_emails) { %w[parent1@household.test parent2@household.test] }
  let(:gate) { described_class.new(allowed_emails) }

  describe "#initialize" do
    it "raises ArgumentError when allowed_emails is empty" do
      expect { described_class.new([]) }.to raise_error(ArgumentError, /allowed_emails/i)
    end

    it "normalizes allowed emails by stripping whitespace and downcasing" do
      normalized_gate = described_class.new(["  Parent1@Household.Test  "])
      expect(normalized_gate.allowed?(email: "parent1@household.test", email_verified: true)).to be(true)
    end
  end

  describe "#allowed?" do
    it "returns true for an allowlisted verified email" do
      expect(gate.allowed?(email: "parent1@household.test", email_verified: true)).to be(true)
      expect(gate.allowed?(email: "PARENT2@HOUSEHOLD.TEST", email_verified: true)).to be(true)
    end

    it "returns false when email_verified is false or nil or string 'true'" do
      expect(gate.allowed?(email: "parent1@household.test", email_verified: false)).to be(false)
      expect(gate.allowed?(email: "parent1@household.test", email_verified: nil)).to be(false)
      expect(gate.allowed?(email: "parent1@household.test", email_verified: "true")).to be(false)
    end

    it "returns false for a non-allowlisted verified email" do
      expect(gate.allowed?(email: "stranger@other.test", email_verified: true)).to be(false)
    end

    it "returns false when email is nil or blank" do
      expect(gate.allowed?(email: nil, email_verified: true)).to be(false)
      expect(gate.allowed?(email: "   ", email_verified: true)).to be(false)
    end

    it "evaluates Rack::Utils.secure_compare across EVERY entry without short-circuiting" do
      allow(Rack::Utils).to receive(:secure_compare).and_call_original

      expect(gate.allowed?(email: "parent1@household.test", email_verified: true)).to be(true)
      expect(Rack::Utils).to have_received(:secure_compare).twice
    end
  end

  describe "#authorize!" do
    it "returns normalized email when allowed" do
      expect(gate.authorize!(email: " Parent1@Household.Test ", email_verified: true))
        .to eq("parent1@household.test")
    end

    it "raises UnauthorizedEmailError when email is not verified" do
      expect { gate.authorize!(email: "parent1@household.test", email_verified: false) }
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
