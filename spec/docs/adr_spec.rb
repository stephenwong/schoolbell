# frozen_string_literal: true

require "date"
require "spec_helper"

RSpec.describe "ADR integrity" do
  let(:adr_dir) { File.expand_path("../../docs/adr", __dir__) }
  let(:readme_path) { File.join(adr_dir, "README.md") }
  let(:template_path) { File.join(adr_dir, "000-template.md") }
  let(:adr_files) do
    Dir.glob(File.join(adr_dir, "[0-9][0-9][0-9]-*.md"))
       .reject { |path| File.basename(path) == "000-template.md" }
       .sort
  end

  let(:required_headings) do
    ["## Status", "## Date", "## Context", "## Decision", "## Rationale", "## Consequences"].freeze
  end
  let(:valid_status_pattern) { /\A(?:Proposed|Accepted|Deprecated|Superseded by ADR-\d{3})\z/ }
  let(:iso_date_pattern) { /\A\d{4}-\d{2}-\d{2}\z/ }

  def section_body(content, heading)
    match = content.match(/^#{Regexp.escape(heading)}\s*\n+(.+?)(?=\n## |\z)/m)
    match ? match[1].strip : ""
  end

  it "includes README.md and 000-template.md" do
    expect(File).to exist(readme_path)
    expect(File).to exist(template_path)
  end

  it "numbers ADRs sequentially starting at 001 with no gaps" do
    expect(adr_files).not_to be_empty
    numbers = adr_files.map { |path| File.basename(path)[0, 3].to_i }
    expect(numbers).to eq((1..adr_files.size).to_a)
  end

  it "gives every ADR the required headings, valid status, and valid ISO date" do
    adr_files.each do |path|
      content = File.read(path)
      required_headings.each do |heading|
        expect(content).to include(heading), "#{File.basename(path)} is missing #{heading}"
      end

      status = section_body(content, "## Status")
      expect(status).to match(valid_status_pattern), "#{File.basename(path)} has invalid status: #{status.inspect}"

      date_str = section_body(content, "## Date")
      expect(date_str).to match(iso_date_pattern), "#{File.basename(path)} has invalid date: #{date_str.inspect}"
      expect { Date.iso8601(date_str) }.not_to raise_error
    end
  end

  it "keeps docs/adr/README.md in sync with all ADR files" do
    readme = File.read(readme_path)
    linked_files = readme.scan(/\((\d{3}-[^)]+\.md)\)/).flatten.reject { |f| f == "000-template.md" }
    actual_files = adr_files.map { |path| File.basename(path) }

    expect(linked_files.sort).to eq(actual_files.sort)
  end

  it "checks README title, status, and date parity with each ADR heading and sections" do
    readme = File.read(readme_path)
    rows = readme.scan(
      /^\|\s*\[(\d{3}-[^)]+\.md)\]\([^)]+\)\s*\|\s*([^|]+?)\s*\|\s*([^|]+?)\s*\|\s*([^|]+?)\s*\|$/
    )
    actual_files = adr_files.map { |path| File.basename(path) }

    expect(rows.map(&:first).sort).to eq(actual_files.sort)

    rows.each do |file, title, status, date|
      content = File.read(File.join(adr_dir, file))
      expect(content.lines.first.strip).to eq("# ADR #{file[0, 3]}: #{title}")
      expect(content.lines.first).to match(/\A# ADR \d{3}: .+\n?\z/)
      expect(section_body(content, "## Status")).to eq(status)
      expect(section_body(content, "## Date")).to eq(date)
    end
  end
end
