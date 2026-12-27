# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/pipeline_context"

# A ticked standalone item that a later newsletter moves a week (BL-003).
RSpec.describe SchoolBell::Ingestion::Pipeline, "with a ticked to-do" do
  include_context "with an ingestion pipeline"

  let(:decisions) { instance_double(SchoolBell::Extraction::OpenRouterDecisionsClient) }

  before { allow(Date).to receive(:today).and_return(Date.new(2030, 4, 1)) }

  def form(date)
    { "title" => "Medical Forms Due", "start_date" => date, "all_day" => true, "year_groups" => ["K-6"],
      "action_required" => true, "confidence" => 0.95, "source_quote" => "Medical forms are due",
      "section_name" => "Reminders" }
  end

  def scan(date, pipeline, nid:)
    html = "<html><body><h1>Week #{nid}</h1><p>Medical forms are due #{date}. #{"News. " * 40}</p></body></html>"
    url = "https://school.example.edu.au/enews?nid=#{nid}"
    stub_extraction(title: "Week #{nid}", events: [form(date)])
    pipeline.ingest(html, source_url: url)
  end

  def ticked_then_moved(matcher)
    pipeline = build_pipeline(duplicate_matcher: matcher)
    old = scan("2030-05-03", pipeline, nid: 1)[:notices].first[:fingerprint]
    repo.set_notice_to_do_done(old, Time.now.utc)
    scan("2030-05-10", pipeline, nid: 2)
    moved = repo.list_notices.find { |notice| notice[:start_date] == "2030-05-10" }
    [repo.get_notice(old), moved]
  end

  it "comes back open and marked with a confident AI answer, and merging leaves it done" do
    allow(decisions).to receive(:decide) do |questions:, **|
      questions.to_h do |key, question|
        next [key, { "noul" => 0.95 }] unless question[:type] == "choice"

        [key, { "choice" => question[:criteria].keys.first, "confidence" => 0.95 }]
      end
    end
    old, moved = ticked_then_moved(SchoolBell::Dedup::DuplicateMatcher.new(decisions_client: decisions))

    expect([old[:to_do_done_at].nil?, moved[:to_do_done_at], moved[:possible_duplicate_of]])
      .to eq([false, nil, old[:fingerprint]])
    expect(repo.merge_notice_into(moved[:fingerprint], old[:fingerprint])[:to_do_done_at]).not_to be_nil
  end

  it "comes back open and unmarked without the AI" do
    _old, moved = ticked_then_moved(duplicate_matcher)

    expect(moved.values_at(:to_do_done_at, :possible_duplicate_of)).to eq([nil, nil])
  end
end
