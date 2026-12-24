# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore_context"
require_relative "../support/invalid_utf8"
require_relative "../support/children_fixtures"
require_relative "../../lib/store/settings_store"

RSpec.describe SchoolBell::Store::SettingsStore do
  include_context "fake firestore"
  let(:settings) { described_class.new(client: fake_client, prefix: "test_") }

  describe "#family_settings default year groups" do
    it "returns an empty array when no family settings document exists" do
      expect(settings.family_settings.default_year_groups).to eq([])
    end

    it "returns saved default year groups" do
      settings.save_default_year_groups(["Year 3", "Kindergarten"])

      expect(settings.family_settings.default_year_groups).to eq(["Kindergarten", "Year 3"])
    end

    it "filters a poisoned legacy default_year_groups document on read (#102)" do
      store["test_settings"] = {
        "family" => {
          default_year_groups: ["Year 9", "year 3", "Year 3", " Year 2 ", invalid_utf8("Year\xFF5"), nil]
        }
      }

      expect(settings.family_settings.default_year_groups).to eq(["Year 2", "Year 3"])
    end
  end

  describe "#save_hidden_words" do
    it "saves both lists together, cleaned, without repeats or wordless entries, up to the limit" do
      expect(settings.family_settings.to_h).to include(hidden_words: [], keep_words: [])

      settings.save_hidden_words([" Mass ", "masses", "&", "<b>OOSH</b>", "x" * 50] + (1..40).map { |i| "word#{i}" },
                                 ["graduation\u202E", "", nil])

      saved = settings.family_settings
      expect(saved.hidden_words.first(3)).to eq(["Mass", "OOSH", "x" * 40])
      expect(saved.hidden_words.size).to eq(30)
      expect(saved.keep_words).to eq(["graduation"])
    end
  end

  describe "#save_children" do
    it "returns nil when the family document has no children key (legacy settings)" do
      expect(settings.family_settings.children).to be_nil

      settings.save_default_year_groups(["Year 4"])

      expect(settings.family_settings.children).to be_nil
      expect(settings.family_settings.default_year_groups).to eq(["Year 4"])
    end

    it "trims names and accepts string-keyed children" do
      result = settings.save_children([
                                        { name: " Mia ", year_group: "Year 3" },
                                        { "name" => "Jack", "year_group" => "Year 5" }
                                      ])

      expected = TEST_CHILDREN[0, 2]
      expect(result).to eq(expected)
      expect(settings.family_settings.children).to eq(expected)
      expect(store.dig("test_settings", "family", :children)).to eq(expected)
    end

    it "drops blank names, nil names, and non-hash children" do
      result = settings.save_children([
                                        { name: "", year_group: "Year 1" },
                                        { name: nil, year_group: "Year 2" },
                                        "garbage",
                                        nil,
                                        { name: " Mia ", year_group: "Year 3" }
                                      ])

      expect(result).to eq([TEST_CHILDREN[0]])
    end

    it "deduplicates identical children and filters invalid years" do
      result = settings.save_children([
                                        { name: " Mia ", year_group: "Year 3" },
                                        { name: "Mia", year_group: "Year 3" },
                                        { name: "Zoe", year_group: "Year 9" }
                                      ])

      expect(result).to eq([TEST_CHILDREN[0]])
    end

    it "strips HTML tags and control/bidi characters from names on save and read" do
      result = settings.save_children([{ name: "<b>Mia</b> \u0001\u202Eevil", year_group: "Year 3" }])

      expect(result).to eq([{ name: "Mia evil", year_group: "Year 3" }])
      expect(settings.family_settings.children).to eq(result)
    end

    it "scrubs invalid UTF-8 in names and drops invalid year groups on save" do
      result = settings.save_children([
                                        { name: invalid_utf8("Mia\xFFx"), year_group: "Year 3" },
                                        { name: "Jack", year_group: invalid_utf8("Year\xFF3") }
                                      ])

      expect(result).to eq([{ name: "Miax", year_group: "Year 3" }])
    end

    it "sanitizes a poisoned stored document on read instead of returning it verbatim" do
      store["test_settings"] = {
        "family" => {
          children: [
            { "name" => "<script>x</script>Ann \u202E", "year_group" => "Year 2" },
            { "name" => invalid_utf8("Bad\xFFName"), "year_group" => "Year 4" }
          ]
        }
      }

      expect(settings.family_settings.children).to eq([
                                                        { name: "xAnn", year_group: "Year 2" },
                                                        { name: "BadName", year_group: "Year 4" }
                                                      ])
      expect(settings.family_settings.default_year_groups).to eq(["Year 2", "Year 4"])
    end

    it "truncates child names to MAX_CHILD_NAME_LENGTH" do
      result = settings.save_children([{ name: "A" * 50, year_group: "Year 1" }])

      expect(result.first[:name].length).to eq(SchoolBell::ValidationConstants::MAX_CHILD_NAME_LENGTH)
    end

    it "caps the number of children at MAX_CHILDREN" do
      children = (1..(SchoolBell::ValidationConstants::MAX_CHILDREN + 1)).map { |i| { name: "Kid#{i}", year_group: "Year 2" } }

      result = settings.save_children(children)

      expect(result.size).to eq(SchoolBell::ValidationConstants::MAX_CHILDREN)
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
      expect(settings.family_settings.default_year_groups).to eq(["Year 6"])

      settings.save_children([
                               { name: "Jack", year_group: "Year 5" },
                               { name: "Mia", year_group: "Year 3" },
                               { name: "Sam", year_group: "Year 3" }
                             ])

      expect(settings.family_settings.default_year_groups).to eq(["Year 3", "Year 5"])
    end

    it "caps stored children and derived defaults at MAX_CHILDREN, dropping later years (#69 store verify)" do
      years = ["Kindergarten", "Year 1", "Year 2", "Year 3", "Year 4", "Year 5", "Year 6"]
      children = years.first(SchoolBell::ValidationConstants::MAX_CHILDREN + 1)
                      .map.with_index { |y, i| { name: "Kid#{i}", year_group: y } }

      result = settings.save_children(children)

      expect(result.size).to eq(SchoolBell::ValidationConstants::MAX_CHILDREN)
      expect(result.map { |c| c[:year_group] }).to eq(years.first(SchoolBell::ValidationConstants::MAX_CHILDREN))
      expect(settings.family_settings.default_year_groups).to eq(years.first(SchoolBell::ValidationConstants::MAX_CHILDREN))
    end

    it "treats an explicitly saved empty children list as configured (no legacy fallback)" do
      settings.save_default_year_groups(["Year 6"])
      settings.save_children(TEST_CHILDREN[0, 1].map(&:dup))

      expect(settings.save_children([])).to eq([])
      expect(settings.family_settings.children).to eq([])
      expect(settings.family_settings.default_year_groups).to eq([])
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
      expect(settings.family_settings.default_year_groups).to eq([])
    end
  end

  describe "#finish_guide" do
    it "is unfinished until that person finishes it" do
      expect(settings.family_settings.guide_finished?("sub-1")).to be(false)

      settings.finish_guide("sub-1")

      expect(settings.family_settings.guide_finished?("sub-1")).to be(true)
      expect(settings.family_settings.guide_finished?("sub-2")).to be(false)
    end

    it "keeps everyone who has finished, once each" do
      %w[sub-1 sub-2 sub-1].each { |sub| settings.finish_guide(sub) }

      expect(store.dig("test_settings", "family", :guide_finished_by)).to eq(%w[sub-1 sub-2])
    end

    it "leaves the children and year groups alone" do
      settings.save_children(TEST_CHILDREN[0, 2])
      years = settings.family_settings.default_year_groups

      settings.finish_guide("sub-1")

      expect(settings.family_settings.children).to eq(TEST_CHILDREN[0, 2])
      expect(settings.family_settings.default_year_groups).to eq(years)
    end

    it "does not make unsaved children look saved" do
      settings.finish_guide("sub-1")

      expect(settings.family_settings.children).to be_nil
      expect(settings.family_settings.default_year_groups).to eq([])
    end

    it "survives saving children afterwards" do
      settings.finish_guide("sub-1")
      settings.save_children(TEST_CHILDREN[0, 1])

      expect(settings.family_settings.guide_finished?("sub-1")).to be(true)
    end
  end
end
