# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/prep_details"

RSpec.describe SchoolBell::PrepDetails do
  let(:idea) { { prep_idea: "Towel" } }

  it "gives the calendar notes first, then an idea only once a parent has used it" do
    records = {
      nothing: {}, stated: { prep_notes: "Wear orange" }, both: idea.merge(prep_notes: "Wear orange"),
      unused: idea, used: idea.merge(prep_idea_used: true)
    }

    expect(records.transform_values { |record| described_class.line(record) }).to eq(
      nothing: nil, stated: "Bring / wear: Wear orange", both: "Bring / wear: Wear orange", unused: nil,
      used: "Bring / wear (AI-generated, not from the newsletter): Towel"
    )
  end

  it "keeps an untouched box from turning a used idea into a note" do
    used = idea.merge(prep_idea_used: true)

    expect(described_class.parent_change(used, { prep_notes: "Towel", title: "Swim" })).to eq(title: "Swim")
    expect(described_class.parent_change(used, { prep_notes: "Goggles" }))
      .to eq(prep_notes: "Goggles", prep_idea_used: false)
    expect(described_class.parent_change(used, { prep_notes: nil })).to eq(prep_notes: nil, prep_idea_used: false)
    expect(described_class.parent_change(used, { title: "Swim" })).to eq(title: "Swim")
  end
end
