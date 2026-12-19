# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../../lib/store/settings_store"

RSpec.describe SchoolBell::Store::SettingsStore do
  let(:store) { {} }
  let(:fake_client) { FakeFirestore::Client.new(store) }
  let(:settings) { described_class.new(client: fake_client, prefix: "test_") }

  describe "#get_default_year_groups" do
    it "returns an empty array when no family settings document exists" do
      expect(settings.get_default_year_groups).to eq([])
    end

    it "returns saved default year groups" do
      settings.save_default_year_groups(["Year 3", "Kindergarten"])

      expect(settings.get_default_year_groups).to eq(["Kindergarten", "Year 3"])
    end
  end

  describe "#save_default_year_groups" do
    it "filters strictly against PRIMARY_YEAR_GROUPS, deduplicates, and preserves canonical order" do
      result = settings.save_default_year_groups(["Year 5", "Invalid Group", "Year 2", "Year 5", "", nil])

      expect(result).to eq(["Year 2", "Year 5"])
      expect(store.dig("test_settings", "family", :default_year_groups)).to eq(["Year 2", "Year 5"])
    end

    it "accepts empty or nil input and clears saved groups" do
      settings.save_default_year_groups(["Year 1"])
      expect(settings.save_default_year_groups(nil)).to eq([])
      expect(settings.get_default_year_groups).to eq([])
    end
  end
end
