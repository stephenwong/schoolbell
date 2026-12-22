# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore_context"
require_relative "../../lib/store/settings_store"

RSpec.describe SchoolBell::Store::SettingsStore do
  include_context "fake firestore"
  let(:settings) { described_class.new(client: fake_client, prefix: "test_") }

  describe "#get_default_year_groups" do
    it "returns an empty array when no family settings document exists" do
      expect(settings.get_default_year_groups).to eq([])
    end

    it "returns saved default year groups" do
      settings.save_default_year_groups(["Year 3", "Kindergarten"])

      expect(settings.get_default_year_groups).to eq(["Kindergarten", "Year 3"])
    end

    it "filters a poisoned legacy default_year_groups document on read (#102)" do
      store["test_settings"] = {
        "family" => {
          default_year_groups: ["Year 9", "year 3", "Year 3", " Year 2 ", "Year\xFF5".dup.force_encoding("UTF-8"), nil]
        }
      }

      expect(settings.get_default_year_groups).to eq(["Year 2", "Year 3"])
    end
  end

  describe "#get_children / #save_children" do
    it "returns nil when the family document has no children key (legacy settings)" do
      expect(settings.get_children).to be_nil

      settings.save_default_year_groups(["Year 4"])

      expect(settings.get_children).to be_nil
      expect(settings.get_default_year_groups).to eq(["Year 4"])
    end

    it "sanitizes names, filters invalid years, and deduplicates identical children" do
      result = settings.save_children([
                                        { name: " Mia ", year_group: "Year 3" },
                                        { "name" => "Jack", "year_group" => "Year 5" },
                                        { name: "Mia", year_group: "Year 3" },
                                        { name: "", year_group: "Year 1" },
                                        { name: "Zoe", year_group: "Year 9" },
                                        { name: nil, year_group: "Year 2" },
                                        "garbage",
                                        nil
                                      ])

      expected = [{ name: "Mia", year_group: "Year 3" }, { name: "Jack", year_group: "Year 5" }]
      expect(result).to eq(expected)
      expect(settings.get_children).to eq(expected)
      expect(store.dig("test_settings", "family", :children)).to eq(expected)
    end

    it "strips HTML tags and control/bidi characters from names on save and read" do
      result = settings.save_children([{ name: "<b>Mia</b> \u0001\u202Eevil", year_group: "Year 3" }])

      expect(result).to eq([{ name: "Mia evil", year_group: "Year 3" }])
      expect(settings.get_children).to eq(result)
    end

    it "scrubs invalid UTF-8 in names and drops invalid year groups on save" do
      result = settings.save_children([
                                        { name: "Mia\xFFx".dup.force_encoding("UTF-8"), year_group: "Year 3" },
                                        { name: "Jack", year_group: "Year\xFF3".dup.force_encoding("UTF-8") }
                                      ])

      expect(result).to eq([{ name: "Miax", year_group: "Year 3" }])
    end

    it "sanitizes a poisoned stored document on read instead of returning it verbatim" do
      store["test_settings"] = {
        "family" => {
          children: [
            { "name" => "<script>x</script>Ann \u202E", "year_group" => "Year 2" },
            { "name" => "Bad\xFFName".dup.force_encoding("UTF-8"), "year_group" => "Year 4" }
          ]
        }
      }

      expect(settings.get_children).to eq([
                                            { name: "xAnn", year_group: "Year 2" },
                                            { name: "BadName", year_group: "Year 4" }
                                          ])
      expect(settings.get_default_year_groups).to eq(["Year 2", "Year 4"])
    end

    it "truncates child names and caps the number of children" do
      long_name = "A" * 50
      children = [{ name: long_name, year_group: "Year 1" }] +
                 (2..8).map { |i| { name: "Kid#{i}", year_group: "Year 2" } }

      result = settings.save_children(children)

      expect(result.size).to eq(SchoolBell::ValidationConstants::MAX_CHILDREN)
      expect(result.first[:name].length).to eq(SchoolBell::ValidationConstants::MAX_CHILD_NAME_LENGTH)
    end

    it "allows the same name in different year groups" do
      result = settings.save_children([
                                        { name: "Mia", year_group: "Year 2" },
                                        { name: "Mia", year_group: "Year 5" }
                                      ])

      expect(result).to eq([{ name: "Mia", year_group: "Year 2" }, { name: "Mia", year_group: "Year 5" }])
    end

    it "derives default year groups from children once children are configured" do
      settings.save_default_year_groups(["Year 6"])
      expect(settings.get_default_year_groups).to eq(["Year 6"])

      settings.save_children([
                               { name: "Jack", year_group: "Year 5" },
                               { name: "Mia", year_group: "Year 3" },
                               { name: "Sam", year_group: "Year 3" }
                             ])

      expect(settings.get_default_year_groups).to eq(["Year 3", "Year 5"])
    end

    it "caps stored children and derived defaults at MAX_CHILDREN, dropping later years (#69 store verify)" do
      years = ["Kindergarten", "Year 1", "Year 2", "Year 3", "Year 4", "Year 5", "Year 6"]
      children = years.map.with_index { |y, i| { name: "Kid#{i}", year_group: y } }

      result = settings.save_children(children)

      expect(result.size).to eq(SchoolBell::ValidationConstants::MAX_CHILDREN)
      expect(result.map { |c| c[:year_group] }).to eq(years.first(SchoolBell::ValidationConstants::MAX_CHILDREN))
      expect(settings.get_default_year_groups).to eq(years.first(SchoolBell::ValidationConstants::MAX_CHILDREN))
    end

    it "treats an explicitly saved empty children list as configured (no legacy fallback)" do
      settings.save_default_year_groups(["Year 6"])
      settings.save_children([{ name: "Mia", year_group: "Year 3" }])

      expect(settings.save_children([])).to eq([])
      expect(settings.get_children).to eq([])
      expect(settings.get_default_year_groups).to eq([])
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
