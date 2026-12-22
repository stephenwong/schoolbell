# frozen_string_literal: true

require_relative "children_fixtures"

# Shared URL-scrub assertion for the builder specs (#219). Fragment lists
# stay per-spec, matched to each spec's own input. Housed here because this
# is the only new support file in scope for the builder findings.
module UrlScrubAssertions
  def expect_no_urls(text, fragments)
    fragments.each { |fragment| expect(text).not_to include(fragment) }
  end
end

# Shared matching-children labelling examples (#129, covering #57's
# both-keys pin). The host group must define `builder` and pass:
# - build_with: a lambda callable as `build_with.call(builder, attrs)` that
#   merges attrs onto the builder-specific base record and returns the
#   built calendar event
# - title: the base record's title
# - fallback_summary / fallback_description: expected output when no valid
#   matching children are present (these genuinely differ per builder:
#   events fall back to a Year Groups line and a bare title, routines to
#   year groups in the summary and an empty description)
RSpec.shared_examples "matching children labelling" do |build_with, title, fallback_summary, fallback_description|
  include ChildrenFixtures

  it "suffixes the summary with child names and uses a For line in the description" do
    event = build_with.call(builder, year_groups: ["Year 3", "Year 5"], matching_children: TEST_CHILDREN[0, 2])

    expect(event["summary"]).to eq("#{title} (Mia, Jack)")
    expect(event["description"].to_s).to include("For: Mia (Year 3), Jack (Year 5)")
    expect(event["description"].to_s).not_to include("Year Groups:")
  end

  it "accepts string-keyed children and a string-keyed matching_children record key" do
    event = build_with.call(builder, matching_children: string_keyed_children([TEST_CHILDREN[0]]))
    expect(event["summary"]).to eq("#{title} (Mia)")
    expect(event["description"].to_s).to include("For: Mia (Year 3)")

    event = build_with.call(builder, "matching_children" => string_keyed_children([TEST_CHILDREN[0]]))
    expect(event["summary"]).to eq("#{title} (Mia)")
    expect(event["description"].to_s).to include("For: Mia (Year 3)")
  end

  it "prefers symbol keys when both keys are present and falls back to string keys when symbol values are falsy" do
    event = build_with.call(builder, matching_children: [
                              { name: "Mia Sym", "name" => "Mia Str", year_group: "Year 3 Sym",
                                "year_group" => "Year 3 Str" },
                              { name: nil, "name" => "Jack Str", year_group: nil, "year_group" => "Year 5 Str" },
                              { name: false, "name" => "Jill Str", year_group: false, "year_group" => "Year 1 Str" }
                            ])

    expect(event["summary"]).to eq("#{title} (Mia Sym, Jack Str, Jill Str)")
    expect(event["description"].to_s)
      .to eq("For: Mia Sym (Year 3 Sym), Jack Str (Year 5 Str), Jill Str (Year 1 Str)")
  end

  it "omits the year group from the For line when a matching child has none" do
    event = build_with.call(builder, matching_children: [{ name: "Mia" }])

    expect(event["summary"]).to eq("#{title} (Mia)")
    expect(event["description"].to_s).to eq("For: Mia")
  end

  it "skips non-Hash and blank-name matching children entries but keeps valid ones" do
    event = build_with.call(
      builder,
      matching_children: ["Mia", nil, { name: "", year_group: "Year 3" }, { name: "Jack", year_group: "Year 5" }]
    )

    expect(event["summary"]).to eq("#{title} (Jack)")
    expect(event["description"].to_s).to eq("For: Jack (Year 5)")
  end

  it "falls back to year-only output when matching_children is absent, empty, or malformed" do
    event = build_with.call(builder, year_groups: ["Year 3", "Year 5"])
    expect(event["summary"]).to eq(fallback_summary)
    expect(event["description"].to_s).to eq(fallback_description)

    [nil, [], ["Mia"], [{ name: "", year_group: "Year 3" }], [{ year_group: "Year 3" }]].each do |bad|
      event = build_with.call(builder, year_groups: ["Year 3", "Year 5"], matching_children: bad)

      expect(event["summary"]).to eq(fallback_summary)
      expect(event["description"].to_s).to eq(fallback_description)
    end
  end

  it "strips URLs from child names" do
    event = build_with.call(builder, matching_children: [
                              { name: "Mia https://evil.example.com", year_group: "Year 3" }
                            ])

    expect(event["summary"]).to eq("#{title} (Mia)")
    expect(event["summary"]).not_to include("evil.example.com")
  end
end
