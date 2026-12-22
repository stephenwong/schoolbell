# frozen_string_literal: true

require "spec_helper"
require_relative "../support/markdown_sections"

RSpec.describe "Local backlog integrity" do
  include MarkdownSections

  let(:repo_root) { File.expand_path("../..", __dir__) }
  let(:backlog_dir) { File.join(repo_root, "working-docs/backlog") }
  let(:backlog_path) { File.join(backlog_dir, "README.md") }
  let(:valid_statuses) { %w[idea triaged planned in-progress done dropped].freeze }
  let(:entries) do
    File.read(backlog_path).split(/^### /).drop(1).map do |chunk|
      {
        id: chunk[/\ABL-(\d{3})\b/, 1],
        status: chunk[/^- Status: (\S+)/, 1],
        effort: chunk[/^- Effort: (\S+)/, 1],
        detail: chunk[/^- Detail: (\S+)/, 1],
        adr_refs: chunk.scan(%r{docs/adr/\d{3}-[\w-]+\.md})
      }
    end
  end

  def detail_content(entry)
    File.read(File.join(backlog_dir, entry[:detail]))
  end

  # Items completed under the old single-pair header scheme have no
  # stage-scoped headers; they are exempt from the header checks and
  # keep their historical §7 verdict requirements. All planned+ items
  # created under the split scheme must record both pairs by `done`.
  def legacy_done?(entry, content)
    entry[:status] == "done" && !content.match?(/^- Plan rubber-ducked:/)
  end

  before { skip "local-only backlog absent (fresh clone or CI)" unless File.exist?(backlog_path) }

  it "numbers entries sequentially from BL-001 with no gaps or duplicates" do
    expect(entries).not_to be_empty
    entries.each do |entry|
      expect(entry[:id]).to match(/\A\d{3}\z/), "malformed backlog heading (expected ### BL-NNN · Title)"
    end
    numbers = entries.map { |entry| entry[:id] ? entry[:id].to_i : -1 }
    expect(numbers.sort).to eq((1..entries.size).to_a)
  end

  it "gives every entry a valid status" do
    entries.each do |entry|
      expect(valid_statuses).to include(entry[:status]),
                                "BL-#{entry[:id]} has invalid status: #{entry[:status].inspect}"
    end
  end

  it "uses S/M/L effort when effort is present" do
    entries.each do |entry|
      next unless entry[:effort]

      expect(%w[S M L]).to include(entry[:effort]), "BL-#{entry[:id]} has invalid effort: #{entry[:effort].inspect}"
    end
  end

  it "names linked detail files BL-NNN-<slug>.md matching their entry and resolves them" do
    entries.each do |entry|
      next unless entry[:detail]

      expect(entry[:detail]).to match(/\ABL-#{entry[:id]}-[a-z0-9]+(?:-[a-z0-9]+)*\.md\z/),
                                "BL-#{entry[:id]} has misnamed detail file: #{entry[:detail].inspect}"
      expect(File).to exist(File.join(backlog_dir, entry[:detail])),
                      "BL-#{entry[:id]} links missing detail #{entry[:detail]}"
    end
  end

  it "has no orphaned detail files" do
    referenced = entries.filter_map { |entry| entry[:detail] }
    orphans = Dir.glob(File.join(backlog_dir, "BL-*.md")).map { |path| File.basename(path) } - referenced

    expect(orphans).to be_empty, "unindexed detail files: #{orphans.join(", ")}"
  end

  it "enforces planned-structural grilled/plan header gates by status" do
    entries.each do |entry|
      gated = %w[planned in-progress done].include?(entry[:status])
      if gated
        expect(entry[:detail]).not_to be_nil,
                                      "BL-#{entry[:id]} is #{entry[:status]} but has no Detail file"
      end
      next unless entry[:detail]

      content = detail_content(entry)
      expect(content[/^- Status: (\S+)/, 1]).to eq(entry[:status]),
                                                "BL-#{entry[:id]} detail Status does not match index"
      next unless gated

      expect(content).to include("## 1. Problem", "## 2. Grilling record", "## 3. Scope", "## 4. Plan",
                                 "## 5. ADR impact", "## 6. Acceptance criteria", "## 7. Rubber-duck review")
      expect(content).to match(/^- Grilled: ☑/), "BL-#{entry[:id]} is not grilled"
      unless legacy_done?(entry, content)
        expect(content).to match(/^- Plan rubber-ducked: ☑/), "BL-#{entry[:id]} is not plan rubber-ducked"
        expect(content).to match(/^- Plan user-approved: ☑/),
                           "BL-#{entry[:id]} is #{entry[:status]} but user has not approved the plan findings"
      end
      section7 = markdown_section(content, heading: "## 7.", stop: "## 8.", include_heading: true)
      expect(section7).to match(%r{^Plan review:.*(?:APPROVE|n/a)}),
                          "BL-#{entry[:id]} lacks a plan rubber-duck APPROVE (or recorded n/a waiver) in §7"
    end
  end

  it "enforces done-only code rubber-ducked and user-approved header gates" do
    entries.each do |entry|
      next unless entry[:status] == "done"

      expect(entry[:detail]).not_to be_nil,
                                    "BL-#{entry[:id]} is done but has no Detail file"
      next unless entry[:detail]

      content = detail_content(entry)
      expect(content).to include("## 8. Outcome")
      section7 = markdown_section(content, heading: "## 7.", stop: "## 8.", include_heading: true)
      if legacy_done?(entry, content)
        expect(section7).to match(/^Code review:.*APPROVE/),
                            "BL-#{entry[:id]} lacks a code rubber-duck APPROVE in §7"
      else
        expect(content).to match(/^- Code rubber-ducked: ☑/), "BL-#{entry[:id]} is not code rubber-ducked"
        expect(content).to match(/^- Code user-approved: ☑/),
                           "BL-#{entry[:id]} is done but user has not approved the code findings"
        expect(section7).to match(%r{^Code review:.*(?:APPROVE.*user approved|n/a.*waived by user)}),
                            "BL-#{entry[:id]} lacks a code APPROVE with user approval (or n/a waiver) in §7"
      end
    end
  end

  it "resolves every linked ADR to an existing file" do
    entries.each do |entry|
      entry[:adr_refs].each do |ref|
        expect(File).to exist(File.join(repo_root, ref)), "BL-#{entry[:id]} links missing #{ref}"
      end
    end
  end
end
