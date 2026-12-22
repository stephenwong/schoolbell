# frozen_string_literal: true

require "date"
require "spec_helper"
require_relative "../support/markdown_sections"

RSpec.describe "ADR integrity" do
  include MarkdownSections

  adr_dir_for_generation = File.expand_path("../../docs/adr", __dir__)
  adr_paths = Dir.glob(File.join(adr_dir_for_generation, "[0-9][0-9][0-9]-*.md"))
                 .reject { |path| File.basename(path) == "000-template.md" }
                 .sort

  let(:adr_dir) { File.expand_path("../../docs/adr", __dir__) }
  let(:readme_path) { File.join(adr_dir, "README.md") }
  let(:template_path) { File.join(adr_dir, "000-template.md") }
  let(:adr_files) do
    Dir.glob(File.join(adr_dir, "[0-9][0-9][0-9]-*.md"))
       .reject { |path| File.basename(path) == "000-template.md" }
       .sort
  end
  let(:readme) { File.read(readme_path) }
  let(:actual_files) { adr_files.map { |path| File.basename(path) } }
  let(:linked_files) do
    readme.scan(/\((\d{3}-[^)]+\.md)\)/).flatten.reject { |file| file == "000-template.md" }
  end
  let(:rows) do
    readme.scan(
      /^\|\s*\[(\d{3}-[^)]+\.md)\]\([^)]+\)\s*\|\s*([^|]+?)\s*\|\s*([^|]+?)\s*\|\s*([^|]+?)\s*\|$/
    )
  end

  let(:required_headings) do
    ["## Status", "## Date", "## Context", "## Decision", "## Rationale", "## Consequences"].freeze
  end
  let(:valid_status_pattern) { /\A(?:Proposed|Accepted|Deprecated|Superseded by ADR-\d{3})\z/ }
  let(:iso_date_pattern) { /\A\d{4}-\d{2}-\d{2}\z/ }

  adr_paths.each do |path|
    basename = File.basename(path)
    it "#{basename} has the required headings, valid status, and valid ISO date" do
      content = File.read(path)
      required_headings.each do |heading|
        expect(content).to include(heading), "#{basename} is missing #{heading}"
      end

      status = markdown_section(content, heading: "## Status", stop: "## ")
      expect(status).to match(valid_status_pattern), "#{basename} has invalid status: #{status.inspect}"

      date_str = markdown_section(content, heading: "## Date", stop: "## ")
      expect(date_str).to match(iso_date_pattern), "#{basename} has invalid date: #{date_str.inspect}"
      expect { Date.iso8601(date_str) }.not_to raise_error, "#{basename} has invalid ISO date: #{date_str.inspect}"
    end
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

  it "keeps docs/adr/README.md in sync with all ADR files" do
    expect(linked_files.sort).to eq(actual_files.sort)
  end

  it "checks README title, status, and date parity with each ADR heading and sections" do
    expect(rows.map(&:first).sort).to eq(actual_files.sort)

    rows.each do |file, title, status, date|
      content = File.read(File.join(adr_dir, file))
      expect(content.lines.first.strip).to eq("# ADR #{file[0, 3]}: #{title}")
      expect(content.lines.first).to match(/\A# ADR \d{3}: .+\n?\z/)
      expect(markdown_section(content, heading: "## Status", stop: "## ")).to eq(status)
      expect(markdown_section(content, heading: "## Date", stop: "## ")).to eq(date)
    end
  end
end
