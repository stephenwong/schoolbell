# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../../lib/ingestion/pipeline"
require_relative "../../lib/store/firestore_repo"

RSpec.describe SchoolBell::Ingestion::Pipeline do
  let(:store) { {} }
  let(:repo) { SchoolBell::Store::FirestoreRepo.new(client: FakeFirestore::Client.new(store), prefix: "test_") }
  let(:html_extractor) { SchoolBell::Ingestion::HtmlExtractor.new }
  let(:url_fetcher) { instance_double(SchoolBell::Ingestion::UrlFetcher) }
  let(:gemini_client) { instance_double(SchoolBell::Extraction::GeminiClient) }
  let(:sanitizer) { SchoolBell::Extraction::Sanitizer.new }
  let(:sample_html) { File.read(File.expand_path("../fixtures/schoolzine_sample.html", __dir__)) }
  let(:source_url) { "https://school.example.edu.au/enews?nid=1" }

  subject(:pipeline) do
    described_class.new(
      html_extractor: html_extractor,
      url_fetcher: url_fetcher,
      gemini_client: gemini_client,
      sanitizer: sanitizer,
      repo: repo,
      model_name: "gemini-2.5-flash"
    )
  end

  before do
    allow(url_fetcher).to receive(:fetch_image).and_return(mime_type: "image/webp", data: "img".b)
  end

  it "extracts, sanitizes, and persists newsletter and notices, then serves from cache on repeat" do
    expect(gemini_client).to receive(:extract).once.and_return(
      "newsletter_title" => "Term 4 Week 9",
      "events" => [
        {
          "title" => "Book Week Parade",
          "start_date" => "2026-08-21",
          "all_day" => false,
          "start_time" => "09:15",
          "year_groups" => ["K-6"],
          "action_required" => false,
          "confidence" => 0.92,
          "source_quote" => "Book Week Parade 9:15am",
          "section_name" => "Important Dates"
        }
      ],
      "routines" => [
        {
          "title" => "Sport Uniform",
          "year_groups" => ["Year 3"],
          "days_of_week" => %w[TU FR],
          "effective_label" => "Term 4",
          "source_quote" => "Year 3 sport days are Tuesday and Friday."
        }
      ]
    )

    first = pipeline.ingest(sample_html, source_url: source_url)
    expect(first[:cached]).to be(false)
    expect(first[:newsletter][:status]).to eq("ok")
    expect(first[:notices].size).to eq(1)
    expect(first[:routines].size).to eq(1)
    expect(first[:routines].first[:title]).to eq("Sport Uniform")

    second = pipeline.ingest(sample_html, source_url: source_url)
    expect(second[:cached]).to be(true)
    expect(second[:notices].size).to eq(1)
    expect(second[:routines].size).to eq(1)
  end

  it "marks the newsletter failed and re-raises on extraction errors" do
    expect(gemini_client).to receive(:extract)
      .and_raise(SchoolBell::Extraction::ExtractionError, "Gemini timeout")

    expect do
      pipeline.ingest(sample_html, source_url: source_url)
    end.to raise_error(SchoolBell::Extraction::ExtractionError, "Gemini timeout")

    sha256 = html_extractor.extract!(sample_html, source_url: source_url)[:sha256]
    record = repo.get_newsletter(sha256)
    expect(record[:status]).to eq("failed")
    expect(record[:error_reason]).to eq("Gemini timeout")
  end

  it "ignores UrlFetchError when fetching candidate images" do
    allow(url_fetcher).to receive(:fetch_image).and_raise(SchoolBell::Ingestion::UrlFetchError, "404")
    expect(gemini_client).to receive(:extract).with(anything, images: []).and_return(
      "newsletter_title" => "No Images",
      "events" => []
    )

    result = pipeline.ingest(sample_html, source_url: source_url)
    expect(result[:cached]).to be(false)
    expect(result[:newsletter][:status]).to eq("ok")
  end

  it "re-runs extraction when force_retry is true even if cached" do
    expect(gemini_client).to receive(:extract).twice.and_return(
      { "newsletter_title" => "First", "events" => [] },
      { "newsletter_title" => "Second", "events" => [] }
    )

    pipeline.ingest(sample_html, source_url: source_url)
    retried = pipeline.ingest(sample_html, source_url: source_url, force_retry: true)
    expect(retried[:cached]).to be(false)
    expect(retried[:newsletter][:newsletter_title]).to eq("Second")
  end

  it "preserves existing notice status, sync_status, and cal_event_id on force_retry re-ingest" do
    event_payload = {
      "newsletter_title" => "Term 4 Week 9",
      "events" => [
        {
          "title" => "Book Week Parade",
          "start_date" => "2026-08-21",
          "all_day" => false,
          "start_time" => "09:15",
          "year_groups" => ["K-6"],
          "action_required" => false,
          "confidence" => 0.92,
          "source_quote" => "Book Week Parade 9:15am",
          "section_name" => "Important Dates"
        }
      ]
    }
    allow(gemini_client).to receive(:extract).and_return(event_payload)

    first = pipeline.ingest(sample_html, source_url: source_url)
    fp = first[:notices].first[:fingerprint]
    repo.update_notice_sync(fp, status: "approved", cal_event_id: "gcal-keep", sync_status: "synced")

    retried = pipeline.ingest(sample_html, source_url: source_url, force_retry: true)
    notice = retried[:notices].first
    expect(notice[:status]).to eq("approved")
    expect(notice[:sync_status]).to eq("synced")
    expect(notice[:cal_event_id]).to eq("gcal-keep")
  end

  it "stops fetching candidate images once the aggregate wall-clock budget is spent" do
    ticks = [0.0, 20.0].each
    allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { ticks.next }
    expect(url_fetcher).not_to receive(:fetch_image)
    expect(gemini_client).to receive(:extract).with(anything, images: []).and_return(
      "newsletter_title" => "Budget Exceeded",
      "events" => []
    )

    result = pipeline.ingest(sample_html, source_url: source_url)
    expect(result[:newsletter][:status]).to eq("ok")
  end
end
