# frozen_string_literal: true

require_relative "fake_firestore"
require_relative "schoolzine_fixture"
require_relative "../../lib/security/log_redactor"
require_relative "../../lib/dedup/duplicate_matcher"
require_relative "../../lib/extraction/open_router_decisions_client"
require_relative "../../lib/ingestion/pipeline"
require_relative "../../lib/store/firestore_repo"

RSpec.shared_context "with an ingestion pipeline" do
  include SchoolzineFixture

  let(:store) { {} }
  let(:repo) { SchoolBell::Store::FirestoreRepo.new(client: FakeFirestore::Client.new(store), prefix: "test_") }
  let(:html_extractor) { SchoolBell::Ingestion::HtmlExtractor.new }
  let(:url_fetcher) { instance_double(SchoolBell::Ingestion::UrlFetcher) }
  let(:extraction_client) { instance_double(SchoolBell::Extraction::OpenRouterClient) }
  let(:sanitizer) { SchoolBell::Extraction::Sanitizer.new }
  let(:sample_html) { read_schoolzine_fixture }
  let(:sample_sha256) { html_extractor.extract!(sample_html, source_url: source_url)[:sha256] }
  let(:source_url) { "https://school.example.edu.au/enews?nid=1" }
  let(:stale_parsed_at) { Time.now.utc - (200 * 86_400) }
  let(:recent_parsed_at) { Time.now.utc - (5 * 86_400) }
  let(:duplicate_matcher) { SchoolBell::Dedup::DuplicateMatcher.new(decisions_client: nil, enabled: false) }
  let(:book_week_event) do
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
  end

  def build_pipeline(**overrides)
    defaults = {
      html_extractor: html_extractor, url_fetcher: url_fetcher, extraction_client: extraction_client,
      sanitizer: sanitizer, repo: repo, model_name: "gemini-2.5-flash", duplicate_matcher: duplicate_matcher
    }
    SchoolBell::Ingestion::Pipeline.new(**defaults, **overrides)
  end

  def stub_extraction(title:, newsletter_date: :unset, events: [])
    payload = { "newsletter_title" => title, "events" => events }
    payload["newsletter_date"] = newsletter_date unless newsletter_date == :unset
    allow(extraction_client).to receive(:extract).and_return(payload)
  end

  def seed_newsletter(status:, title:, parsed_at: :unset, sha256: sample_sha256)
    attrs = { source_url: source_url, status: status, newsletter_title: title }
    attrs[:parsed_at] = parsed_at unless parsed_at == :unset
    repo.save_newsletter(sha256, attrs)
  end

  def failed_newsletter_record
    repo.get_newsletter(sample_sha256)
  end

  def stub_mark_failed_failure(logger:)
    failing_pipeline = build_pipeline(logger: logger)
    allow(extraction_client).to receive(:extract)
      .and_raise(SchoolBell::Extraction::ExtractionError, "OpenRouter timeout")
    allow(repo).to receive(:save_newsletter).and_raise(RuntimeError, "save boom")
    failing_pipeline
  end

  subject(:pipeline) { build_pipeline }

  before do
    allow(url_fetcher).to receive(:fetch_image).and_return(mime_type: "image/webp", data: "img".b)
  end
end
