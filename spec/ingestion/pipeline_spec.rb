# frozen_string_literal: true

require "spec_helper"
require "timeout"
require_relative "../support/fake_firestore"
require_relative "../support/schoolzine_fixture"
require_relative "../../lib/security/log_redactor"
require_relative "../../lib/calendar/duplicate_matcher"
require_relative "../../lib/ingestion/pipeline"
require_relative "../../lib/store/firestore_repo"

RSpec.describe SchoolBell::Ingestion::Pipeline do
  include SchoolzineFixture

  let(:store) { {} }
  let(:repo) { SchoolBell::Store::FirestoreRepo.new(client: FakeFirestore::Client.new(store), prefix: "test_") }
  let(:html_extractor) { SchoolBell::Ingestion::HtmlExtractor.new }
  let(:url_fetcher) { instance_double(SchoolBell::Ingestion::UrlFetcher) }
  let(:gemini_client) { instance_double(SchoolBell::Extraction::GeminiClient) }
  let(:sanitizer) { SchoolBell::Extraction::Sanitizer.new }
  let(:sample_html) { read_schoolzine_fixture }
  let(:sample_sha256) { html_extractor.extract!(sample_html, source_url: source_url)[:sha256] }
  let(:source_url) { "https://school.example.edu.au/enews?nid=1" }
  let(:stale_parsed_at) { Time.now.utc - (200 * 86_400) }
  let(:recent_parsed_at) { Time.now.utc - (5 * 86_400) }
  let(:duplicate_matcher) { SchoolBell::Calendar::DuplicateMatcher.new(decisions_client: nil, enabled: false) }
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
      html_extractor: html_extractor, url_fetcher: url_fetcher, gemini_client: gemini_client,
      sanitizer: sanitizer, repo: repo, model_name: "gemini-2.5-flash", duplicate_matcher: duplicate_matcher
    }
    described_class.new(**defaults, **overrides)
  end

  def stub_gemini(title:, newsletter_date: :unset, events: [])
    payload = { "newsletter_title" => title, "events" => events }
    payload["newsletter_date"] = newsletter_date unless newsletter_date == :unset
    allow(gemini_client).to receive(:extract).and_return(payload)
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
    allow(gemini_client).to receive(:extract)
      .and_raise(SchoolBell::Extraction::ExtractionError, "Gemini timeout")
    allow(repo).to receive(:save_newsletter).and_raise(RuntimeError, "save boom")
    failing_pipeline
  end

  subject(:pipeline) { build_pipeline }

  before do
    allow(url_fetcher).to receive(:fetch_image).and_return(mime_type: "image/webp", data: "img".b)
  end

  it "extracts, sanitizes, and persists newsletter and notices, then serves from cache on repeat" do
    expect(gemini_client).to receive(:extract).once.and_return(
      "newsletter_title" => "Term 4 Week 9",
      "events" => [
        book_week_event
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

  it "persists a valid extracted newsletter_date and falls back to the scan date for an invalid one" do
    printed = (Date.today - 21).iso8601
    stub_gemini(title: "Term 4 Week 9", newsletter_date: printed)

    first = pipeline.ingest(sample_html, source_url: source_url)
    expect(first[:newsletter][:newsletter_date]).to eq(printed)

    seed_newsletter(status: "failed", title: "x")
    stub_gemini(title: "Term 4 Week 9", newsletter_date: "not-a-date")

    retried = pipeline.ingest(sample_html, source_url: source_url, force_retry: true)
    expect(retried[:newsletter][:newsletter_date])
      .to match(/\A\d{4}-\d{2}-\d{2}\z/)
    expect(retried[:newsletter][:newsletter_date])
      .to be_between((Time.now.getlocal.to_date - 1).iso8601, (Time.now.getlocal.to_date + 1).iso8601)
  end

  def expected_fixture_heading_date
    reference = Time.now.getlocal.to_date
    year = Date.new(reference.year, 12, 8) <= reference ? reference.year : reference.year - 1
    Date.new(year, 12, 8).iso8601
  end

  it "persists the captured h1 heading and its parsed date on ok saves" do
    stub_gemini(title: "Term 4 Week 9")

    result = pipeline.ingest(sample_html, source_url: source_url)

    expect(result[:newsletter][:newsletter_heading]).to eq("Newsletter 8th December, Term 4 Week 9")
    expect(result[:newsletter][:newsletter_heading_date]).to eq(expected_fixture_heading_date)
  end

  it "persists the captured heading and parsed date on failed saves" do
    allow(gemini_client).to receive(:extract)
      .and_raise(SchoolBell::Extraction::ExtractionError, "Gemini timeout")

    expect { pipeline.ingest(sample_html, source_url: source_url) }
      .to raise_error(SchoolBell::Extraction::ExtractionError)

    record = failed_newsletter_record
    expect(record[:newsletter_heading]).to eq("Newsletter 8th December, Term 4 Week 9")
    expect(record[:newsletter_heading_date]).to eq(expected_fixture_heading_date)
  end

  it "clears heading fields when the same cleaned text re-ingests without an h1" do
    stub_gemini(title: "Term 4 Week 9")
    with_h1 = "<html><body><h1>Newsletter 8th December, Term 4 Week 9</h1><p>Body text here</p></body></html>"
    demoted = "<html><body><p>Newsletter 8th December, Term 4 Week 9</p><p>Body text here</p></body></html>"

    first = pipeline.ingest(with_h1, source_url: source_url)
    expect(first[:newsletter][:newsletter_heading]).to eq("Newsletter 8th December, Term 4 Week 9")

    retried = pipeline.ingest(demoted, source_url: source_url, force_retry: true)
    expect(retried[:newsletter][:sha256]).to eq(first[:newsletter][:sha256])
    expect(retried[:newsletter][:newsletter_heading]).to be_nil
    expect(retried[:newsletter][:newsletter_heading_date]).to be_nil
  end

  it "does not backfill heading fields on a paste-refetch cache hit" do
    seed_newsletter(status: "ok", title: "Legacy Title", parsed_at: Time.now.utc)
    expect(gemini_client).not_to receive(:extract)

    result = pipeline.ingest(sample_html, source_url: source_url)

    expect(result[:cached]).to be(true)
    expect(repo.get_newsletter(sample_sha256)[:newsletter_heading]).to be_nil
    expect(repo.get_newsletter(sample_sha256)[:newsletter_heading_date]).to be_nil
  end

  it "marks the newsletter failed and re-raises on extraction errors" do
    expect(gemini_client).to receive(:extract)
      .and_raise(SchoolBell::Extraction::ExtractionError, "Gemini timeout")

    expect do
      pipeline.ingest(sample_html, source_url: source_url)
    end.to raise_error(SchoolBell::Extraction::ExtractionError, "Gemini timeout")

    record = failed_newsletter_record
    expect(record[:status]).to eq("failed")
    expect(record[:error_reason]).to eq("Gemini timeout")
  end

  it "ignores UrlFetchError when fetching candidate images" do
    allow(url_fetcher).to receive(:fetch_image).and_raise(SchoolBell::Ingestion::UrlFetchError, "404")
    expect(gemini_client).to receive(:extract).with(anything, images: [], deadline: kind_of(Numeric)).and_return(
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
        book_week_event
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

  describe "BL-025 pinned rescan/retry and sibling reconciliation" do
    def modified_html
      "<html><body><h1>Newsletter 8th December, Term 4 Week 9</h1><p>Body text here</p>" \
        "<p>Extra paragraph changes the cleaned text</p></body></html>"
    end

    def content_sha_for(html)
      html_extractor.extract!(html, source_url: source_url)[:sha256]
    end

    def first_ingest_with_event(ingesting_pipeline = pipeline)
      allow(gemini_client).to receive(:extract).and_return(
        "newsletter_title" => "Term 4 Week 9", "events" => [book_week_event], "routines" => []
      )
      ingesting_pipeline.ingest(sample_html, source_url: source_url)
    end

    def stub_same_event_extraction
      allow(gemini_client).to receive(:extract).and_return(
        "newsletter_title" => "Term 4 Week 9", "events" => [book_week_event], "routines" => []
      )
    end

    def seed_sibling(sha:, source:, status: "ok", heading_date: :unset)
      attrs = { source_url: source, status: status, newsletter_title: "Term 4 Week 9" }
      attrs[:newsletter_heading] = "Newsletter 8th December, Term 4 Week 9"
      attrs[:newsletter_heading_date] = heading_date unless heading_date == :unset
      repo.save_newsletter(sha, attrs)
    end

    it "pins a changed-page rescan to the clicked newsletter sha with no content-sha document" do
      first = first_ingest_with_event
      keeper_sha = first[:newsletter][:sha256]
      new_event = book_week_event.merge("title" => "Year 3 Assembly", "start_date" => "2026-08-24",
                                        "source_quote" => "Year 3 Assembly 9am")
      allow(gemini_client).to receive(:extract).and_return(
        "newsletter_title" => "Term 4 Week 9 Revised", "events" => [book_week_event, new_event], "routines" => []
      )

      retried = pipeline.ingest(modified_html, source_url: source_url, force_retry: true,
                                               previous_sha256: keeper_sha)

      expect(retried[:newsletter][:sha256]).to eq(keeper_sha)
      expect(repo.get_newsletter(content_sha_for(modified_html))).to be_nil
      expect(repo.list_newsletters.size).to eq(1)
      expect(repo.get_newsletter(keeper_sha)[:newsletter_title]).to eq("Term 4 Week 9 Revised")
      expect(retried[:notices].size).to eq(2)
      expect(retried[:notices].map { |n| n[:newsletter_sha256] }.uniq).to eq([keeper_sha])
    end

    it "marks the clicked newsletter failed under its own sha when a changed-page rescan extraction fails" do
      first = first_ingest_with_event
      keeper_sha = first[:newsletter][:sha256]
      allow(gemini_client).to receive(:extract)
        .and_raise(SchoolBell::Extraction::ExtractionError, "Gemini timeout")

      expect do
        pipeline.ingest(modified_html, source_url: source_url, force_retry: true, previous_sha256: keeper_sha)
      end.to raise_error(SchoolBell::Extraction::ExtractionError)

      expect(repo.get_newsletter(keeper_sha)[:status]).to eq("failed")
      expect(repo.get_newsletter(content_sha_for(modified_html))).to be_nil
    end

    it "re-points sibling-stamped items and deletes the empty sibling on a pinned rescan, idempotently" do
      first = first_ingest_with_event
      keeper_sha = first[:newsletter][:sha256]
      sibling_sha = "b" * 64
      seed_sibling(sha: sibling_sha, source: source_url,
                   heading_date: first[:newsletter][:newsletter_heading_date])
      repo.upsert_notice("fp-sibling-new", { title: "Sibling Only Event", start_date: "2026-12-10",
                                             all_day: true, year_groups: ["Year 3"],
                                             newsletter_sha256: sibling_sha, status: "pending" })
      repo.upsert_notice("fp-sibling-merged", { title: "Merged Sibling Event", start_date: "2026-12-11",
                                                all_day: true, year_groups: ["Year 3"],
                                                newsletter_sha256: sibling_sha, status: "merged",
                                                merged_into: first[:notices].first[:fingerprint] })
      repo.upsert_routine("rfp-sibling", { title: "Sibling Routine", days_of_week: ["WE"],
                                           year_groups: ["Year 3"], newsletter_sha256: sibling_sha })
      stub_same_event_extraction

      result = pipeline.ingest(modified_html, source_url: source_url, force_retry: true,
                                              previous_sha256: keeper_sha)
      # First click alone must heal the duplicate (not only after a second rescan).
      expect(repo.get_newsletter(sibling_sha)).to be_nil
      expect(repo.get_notice("fp-sibling-new")[:newsletter_sha256]).to eq(keeper_sha)
      expect(repo.get_notice("fp-sibling-merged")[:newsletter_sha256]).to eq(keeper_sha)
      expect(repo.get_routine("rfp-sibling")[:newsletter_sha256]).to eq(keeper_sha)
      second = pipeline.ingest(modified_html, source_url: source_url, force_retry: true,
                                              previous_sha256: keeper_sha)

      expect(result[:newsletter][:sha256]).to eq(keeper_sha)
      expect(second[:newsletter][:sha256]).to eq(keeper_sha)
      expect(repo.get_newsletter(sibling_sha)).to be_nil
      expect(repo.list_newsletters.map { |n| n[:sha256] }).to eq([keeper_sha])
      expect(repo.get_notice("fp-sibling-new")[:newsletter_sha256]).to eq(keeper_sha)
      expect(repo.get_notice("fp-sibling-merged")[:newsletter_sha256]).to eq(keeper_sha)
      expect(repo.get_routine("rfp-sibling")[:newsletter_sha256]).to eq(keeper_sha)
    end

    it "leaves a different-source-url, failed, or undated sibling untouched during reconciliation" do
      first = first_ingest_with_event
      keeper_sha = first[:newsletter][:sha256]
      heading_date = first[:newsletter][:newsletter_heading_date]
      diff_url_sha = "c" * 64
      failed_sha = "d" * 64
      undated_sha = "e" * 64
      seed_sibling(sha: diff_url_sha, source: "https://school.example.edu.au/enews?nid=2",
                   heading_date: heading_date)
      seed_sibling(sha: failed_sha, source: source_url, status: "failed", heading_date: heading_date)
      seed_sibling(sha: undated_sha, source: source_url)
      repo.upsert_notice("fp-diff-url", { title: "Other Issue Event", start_date: "2026-12-10", all_day: true,
                                          year_groups: ["Year 3"], newsletter_sha256: diff_url_sha,
                                          status: "pending" })
      stub_same_event_extraction

      pipeline.ingest(modified_html, source_url: source_url, force_retry: true, previous_sha256: keeper_sha)

      expect(repo.get_newsletter(diff_url_sha)[:status]).to eq("ok")
      expect(repo.get_newsletter(failed_sha)[:status]).to eq("failed")
      expect(repo.get_newsletter(undated_sha)[:status]).to eq("ok")
      expect(repo.get_notice("fp-diff-url")[:newsletter_sha256]).to eq(diff_url_sha)
    end

    it "does not reconcile on a plain fetch, and treats a blank previous_sha256 as a plain fetch" do
      first = first_ingest_with_event
      sibling_sha = "b" * 64
      seed_sibling(sha: sibling_sha, source: source_url,
                   heading_date: first[:newsletter][:newsletter_heading_date])
      stub_same_event_extraction

      fetched = pipeline.ingest(modified_html, source_url: source_url)
      blank_pinned = pipeline.ingest(modified_html, source_url: source_url, force_retry: true,
                                                    previous_sha256: "  ")

      expect(fetched[:newsletter][:sha256]).to eq(content_sha_for(modified_html))
      expect(blank_pinned[:newsletter][:sha256]).to eq(content_sha_for(modified_html))
      expect(repo.get_newsletter(first[:newsletter][:sha256])).not_to be_nil
      expect(repo.get_newsletter(sibling_sha)).not_to be_nil
    end

    it "returns ok and logs a warn when reconciliation fails, leaving the keeper ok" do
      logger = instance_double(SchoolBell::Security::LogRedactor)
      allow(logger).to receive(:warn)
      failing_pipeline = build_pipeline(logger: logger)
      first = first_ingest_with_event(failing_pipeline)
      keeper_sha = first[:newsletter][:sha256]
      sibling_sha = "b" * 64
      seed_sibling(sha: sibling_sha, source: source_url,
                   heading_date: first[:newsletter][:newsletter_heading_date])
      allow(repo).to receive(:reassign_notice_newsletter_sha256).and_raise(RuntimeError, "firestore boom")
      stub_same_event_extraction

      result = failing_pipeline.ingest(modified_html, source_url: source_url, force_retry: true,
                                                      previous_sha256: keeper_sha)

      expect(result[:newsletter][:status]).to eq("ok")
      expect(result[:newsletter][:sha256]).to eq(keeper_sha)
      expect(repo.get_newsletter(keeper_sha)[:status]).to eq("ok")
      expect(repo.get_newsletter(sibling_sha)).not_to be_nil
      expect(logger).to have_received(:warn).with(hash_including(event: "newsletter_duplicate_reconcile_failed"))
    end

    it "still returns ok when the reconcile-failure warn log itself raises" do
      logger = instance_double(SchoolBell::Security::LogRedactor)
      allow(logger).to receive(:warn).and_raise(RuntimeError, "logger boom")
      raising_pipeline = build_pipeline(logger: logger)
      first = first_ingest_with_event(raising_pipeline)
      keeper_sha = first[:newsletter][:sha256]
      seed_sibling(sha: "b" * 64, source: source_url,
                   heading_date: first[:newsletter][:newsletter_heading_date])
      allow(repo).to receive(:reassign_notice_newsletter_sha256).and_raise(RuntimeError, "firestore boom")
      stub_same_event_extraction

      result = raising_pipeline.ingest(modified_html, source_url: source_url, force_retry: true,
                                                      previous_sha256: keeper_sha)

      expect(result[:newsletter][:status]).to eq("ok")
      expect(repo.get_newsletter(keeper_sha)[:status]).to eq("ok")
    end

    it "does not serve a content-sha cache hit when pinned to a different sha" do
      first = first_ingest_with_event
      keeper_sha = first[:newsletter][:sha256]
      stub_same_event_extraction
      pipeline.ingest(modified_html, source_url: source_url)
      expect(repo.get_newsletter(content_sha_for(modified_html))).not_to be_nil

      retried = pipeline.ingest(modified_html, source_url: source_url, previous_sha256: keeper_sha)

      expect(retried[:cached]).to be(false)
      expect(retried[:newsletter][:sha256]).to eq(keeper_sha)
      expect(repo.list_newsletters.map { |n| n[:sha256] }).to eq([keeper_sha])
    end

    it "processes every sibling and emits reconciled events through a real LogRedactor" do
      io = StringIO.new
      real_pipeline = build_pipeline(logger: SchoolBell::Security::LogRedactor.new(io: io))
      first = first_ingest_with_event(real_pipeline)
      keeper_sha = first[:newsletter][:sha256]
      %w[b c].each do |char|
        seed_sibling(sha: char * 64, source: source_url,
                     heading_date: first[:newsletter][:newsletter_heading_date])
      end
      repo.upsert_notice("fp-second-sibling", { title: "Second Sibling Event", start_date: "2026-12-12",
                                                all_day: true, year_groups: ["Year 3"],
                                                newsletter_sha256: "c" * 64, status: "pending" })
      stub_same_event_extraction

      result = real_pipeline.ingest(modified_html, source_url: source_url, force_retry: true,
                                                   previous_sha256: keeper_sha)

      expect(result[:newsletter][:sha256]).to eq(keeper_sha)
      expect(repo.list_newsletters.map { |n| n[:sha256] }).to eq([keeper_sha])
      expect(repo.get_notice("fp-second-sibling")[:newsletter_sha256]).to eq(keeper_sha)
      expect(io.string).to include("newsletter_duplicate_reconciled")
      expect(io.string).not_to include("newsletter_duplicate_reconcile_failed")
    end

    it "skips reconciliation when the deadline has expired by cleanup time" do
      io = StringIO.new
      real_pipeline = build_pipeline(logger: SchoolBell::Security::LogRedactor.new(io: io))
      first = first_ingest_with_event
      keeper_sha = first[:newsletter][:sha256]
      sibling_sha = "b" * 64
      seed_sibling(sha: sibling_sha, source: source_url,
                   heading_date: first[:newsletter][:newsletter_heading_date])
      expired = { value: false }
      clock = -> { expired[:value] ? 1_000.0 : 0.0 }
      deadline = SchoolBell::Ingestion::Deadline.new(50.0, clock: clock)
      allow(repo).to receive(:save_newsletter).and_wrap_original do |original, *args, **kwargs|
        expired[:value] = true
        original.call(*args, **kwargs)
      end
      stub_same_event_extraction

      result = real_pipeline.ingest(modified_html, source_url: source_url, force_retry: true,
                                                   previous_sha256: keeper_sha, deadline: deadline)

      expect(result[:newsletter][:status]).to eq("ok")
      expect(repo.get_newsletter(sibling_sha)).not_to be_nil
      expect(io.string).to include("newsletter_duplicate_reconcile_skipped")
      expect(io.string).not_to include("newsletter_duplicate_reconcile_failed")
    end
  end

  it "stops fetching candidate images once the aggregate wall-clock budget is spent" do
    ticks = [0.0, 0.0, 20.0].each
    allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { ticks.next }
    expect(url_fetcher).not_to receive(:fetch_image)
    expect(gemini_client).to receive(:extract).with(anything, images: [], deadline: kind_of(Numeric)).and_return(
      "newsletter_title" => "Budget Exceeded",
      "events" => []
    )

    result = pipeline.ingest(sample_html, source_url: source_url)
    expect(result[:newsletter][:status]).to eq("ok")
  end

  it "uses an injected clock for the ingestion deadline without stubbing Process" do
    ticks = [0.0, 0.0, 20.0].each
    clock_pipeline = build_pipeline(clock: -> { ticks.next })
    expect(url_fetcher).not_to receive(:fetch_image)
    expect(gemini_client).to receive(:extract).with(anything, images: [], deadline: kind_of(Numeric)).and_return(
      "newsletter_title" => "Injected Clock",
      "events" => []
    )

    result = clock_pipeline.ingest(sample_html, source_url: source_url)
    expect(result[:newsletter][:status]).to eq("ok")
  end

  it "logs auto-dropped items and skips persisting them" do
    logger = instance_double(SchoolBell::Security::LogRedactor)
    matcher = instance_double(SchoolBell::Calendar::DuplicateMatcher)
    logged_pipeline = build_pipeline(
      model_name: "gemini-3.5-flash-lite", duplicate_matcher: matcher, logger: logger
    )
    allow(gemini_client).to receive(:extract).and_return(
      "newsletter_title" => "Term 4 Week 10",
      "events" => [
        {
          "title" => "Local Sponsor Ad",
          "start_date" => "2026-11-20",
          "all_day" => true,
          "year_groups" => [],
          "confidence" => 0.5,
          "source_quote" => "Visit our sponsor"
        }
      ],
      "routines" => []
    )
    expect(matcher).to receive(:match_all).and_return(
      events: [],
      routines: [],
      dropped: [
        {
          kind: "event",
          title: "Local Sponsor Ad",
          reason: "low_relevance",
          score: 0.12,
          matched_fingerprint: nil
        }
      ]
    )
    expect(logger).to receive(:info).with(
      hash_including(
        event: "ingestion_item_dropped",
        kind: "event",
        title: "Local Sponsor Ad",
        reason: "low_relevance",
        score: 0.12,
        matched_fingerprint: nil
      )
    )

    result = logged_pipeline.ingest(sample_html, source_url: source_url)
    expect(result[:notices]).to be_empty
    expect(repo.list_notices).to be_empty
  end

  it "still persists when dropped-item logging raises" do
    logger = instance_double(SchoolBell::Security::LogRedactor)
    matcher = instance_double(SchoolBell::Calendar::DuplicateMatcher)
    raising_pipeline = build_pipeline(duplicate_matcher: matcher, logger: logger)
    allow(gemini_client).to receive(:extract).and_return(
      "newsletter_title" => "Term 4 Week 10", "events" => [], "routines" => []
    )
    allow(matcher).to receive(:match_all).and_return(
      events: [],
      routines: [],
      dropped: [
        {
          kind: "event",
          title: "Local Sponsor Ad",
          reason: "low_relevance",
          score: 0.12,
          matched_fingerprint: nil
        }
      ]
    )
    allow(logger).to receive(:info).and_raise(RuntimeError, "logger boom")

    result = raising_pipeline.ingest(sample_html, source_url: source_url)

    expect(result[:cached]).to be(false)
    expect(result[:newsletter][:status]).to eq("ok")
    expect(repo.list_notices).to be_empty
  end

  def ingest_two_weeks
    first_html = "<html><body><p>Newsletter Week 1</p></body></html>"
    second_html = "<html><body><p>Newsletter Week 2</p></body></html>"
    allow(gemini_client).to receive(:extract).and_return(
      { "newsletter_title" => "Week 1",
        "events" => [{ "title" => "Cross Country Carnival", "start_date" => "2026-08-21", "all_day" => false,
                       "year_groups" => ["K-6"], "confidence" => 0.95,
                       "source_quote" => "Cross Country Carnival 21 Aug" }],
        "routines" => [{ "title" => "Sports Day", "year_groups" => ["Year 1"], "days_of_week" => ["FR"],
                         "source_quote" => "Year 1 Sports Day every Friday." }] },
      { "newsletter_title" => "Week 2",
        "events" => [{ "title" => "Annual Cross Country Carnival", "start_date" => "2026-08-21",
                       "start_time" => "09:30", "location" => "Main Oval", "all_day" => false,
                       "year_groups" => ["K-6"], "confidence" => 0.95,
                       "source_quote" => "Annual Cross Country Carnival 9:30am Main Oval" }],
        "routines" => [{ "title" => "Sport Uniform Day", "year_groups" => ["Year 1"], "days_of_week" => ["FR"],
                         "effective_label" => "Term 3",
                         "source_quote" => "Year 1 Sport Uniform Day every Friday." }] }
    )
    first = pipeline.ingest(first_html, source_url: source_url)
    event_fp = first[:notices].first[:fingerprint]
    routine_fp = first[:routines].first[:fingerprint]
    repo.update_notice_sync(event_fp, status: "approved", cal_event_id: "gcal-1", sync_status: "synced")
    repo.update_routine_sync(routine_fp, status: "approved", cal_event_id: "gcal-r1", sync_status: "synced")
    second = pipeline.ingest(second_html, source_url: source_url)
    { second: second, event_fp: event_fp, routine_fp: routine_fp }
  end

  it "marks an approved event updated when new details arrive" do
    result = ingest_two_weeks
    second = result[:second]
    event_fp = result[:event_fp]

    expect(second[:notices].size).to eq(1)
    updated_event = second[:notices].first
    expect(updated_event[:fingerprint]).to eq(event_fp)
    expect(updated_event[:status]).to eq("approved")
    expect(updated_event[:start_time]).to eq("09:30")
    expect(updated_event[:location]).to eq("Main Oval")
    expect(updated_event[:details_updated]).to be(true)
  end

  it "deduplicates a repeated routine and keeps it approved when new details arrive" do
    result = ingest_two_weeks
    second = result[:second]
    routine_fp = result[:routine_fp]

    expect(second[:routines].size).to eq(1)
    expect(second[:routines].first[:fingerprint]).to eq(routine_fp)
    expect(second[:routines].first[:status]).to eq("approved")
    expect(repo.list_routines.size).to eq(1)
  end

  it "shares one deadline across image fetches and Gemini extraction and records failure" do
    now = 0.0
    allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { now }
    expect(url_fetcher).to receive(:fetch_image).with(anything, deadline: kind_of(Numeric)) do
      now = 60.0
      raise SchoolBell::Ingestion::UrlFetchError, "timeout"
    end
    expect(gemini_client).to receive(:extract) do |_text, images:, deadline:|
      expect(images).to eq([])
      expect(deadline).to be <= 50.0
      raise SchoolBell::Extraction::ExtractionError, "Newsletter ingestion exceeded total time budget"
    end

    expect { pipeline.ingest(sample_html, source_url: source_url) }
      .to raise_error(SchoolBell::Extraction::ExtractionError, /budget/i)

    expect(failed_newsletter_record[:status]).to eq("failed")
  end

  it "keeps the persist failure rescue list ordered and complete" do
    expected = [
      SchoolBell::QuotaErrors::QuotaError,
      SchoolBell::Extraction::ExtractionError,
      SchoolBell::Extraction::SanitizationError
    ]

    expect(SchoolBell::Ingestion::Pipeline::PERSIST_FAILURE_ERRORS).to eq(expected)
  end

  it "marks failed and re-raises the original error when a mid-persist upsert fails" do
    matcher = instance_double(SchoolBell::Calendar::DuplicateMatcher)
    failing_pipeline = build_pipeline(duplicate_matcher: matcher)
    stub_gemini(title: "Term 4 Week 9")
    events = [1, 2].map do |i|
      { fingerprint: "fp-#{i}",
        event: { "title" => "Event #{i}", "start_date" => "2026-08-21", "confidence" => 0.9 } }
    end
    allow(matcher).to receive(:match_all).and_return(events: events, routines: [], dropped: [])
    upsert_calls = 0
    allow(repo).to receive(:upsert_notice) do |fp, _payload|
      upsert_calls += 1
      raise SchoolBell::Store::FirestoreRestClient::Error, "firestore unavailable" if upsert_calls == 2

      { fingerprint: fp }
    end

    expect { failing_pipeline.ingest(sample_html, source_url: source_url) }
      .to raise_error(SchoolBell::Store::FirestoreRestClient::Error, "firestore unavailable")

    expect(failed_newsletter_record[:status]).to eq("failed")
    expect(SchoolBell::Ingestion::Pipeline::PERSIST_FAILURE_ERRORS)
      .not_to include(SchoolBell::Store::FirestoreRestClient::Error)
  end

  it "surfaces the original error when marking the newsletter failed also fails" do
    logger = instance_double(SchoolBell::Security::LogRedactor)
    allow(logger).to receive(:warn)
    failing_pipeline = stub_mark_failed_failure(logger: logger)

    expect { failing_pipeline.ingest(sample_html, source_url: source_url) }
      .to raise_error(SchoolBell::Extraction::ExtractionError, "Gemini timeout")
    expect(logger).to have_received(:warn).with(hash_including(event: "newsletter_mark_failed_failed"))
  end

  it "surfaces the original error when marking failed also fails and no logger is configured" do
    failing_pipeline = stub_mark_failed_failure(logger: nil)

    expect { failing_pipeline.ingest(sample_html, source_url: source_url) }
      .to raise_error(SchoolBell::Extraction::ExtractionError, "Gemini timeout")
  end

  it "still surfaces the original error when failure logging itself raises" do
    logger = instance_double(SchoolBell::Security::LogRedactor)
    allow(logger).to receive(:warn).and_raise(RuntimeError, "logger boom")
    failing_pipeline = stub_mark_failed_failure(logger: logger)

    expect { failing_pipeline.ingest(sample_html, source_url: source_url) }
      .to raise_error(SchoolBell::Extraction::ExtractionError, "Gemini timeout")
  end

  it "stops persisting at the deadline, marks failed, and attempts no upserts" do
    matcher = instance_double(SchoolBell::Calendar::DuplicateMatcher)
    deadline_pipeline = build_pipeline(duplicate_matcher: matcher)
    stub_gemini(title: "Term 4 Week 9")
    events = Array.new(100) do |i|
      { fingerprint: "fp-#{i}",
        event: { "title" => "Event #{i}", "start_date" => "2026-08-21", "confidence" => 0.9 } }
    end
    allow(matcher).to receive(:match_all).and_return(events: events, routines: [], dropped: [])
    expect(repo).not_to receive(:upsert_notice)
    past_deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) - 1.0

    expect { deadline_pipeline.ingest(sample_html, source_url: source_url, deadline: past_deadline) }
      .to raise_error(SchoolBell::Extraction::ExtractionError)

    expect(failed_newsletter_record[:status]).to eq("failed")
  end

  it "runs only one extraction for concurrent identical ingests and caches the second" do
    entered = Queue.new
    release = Queue.new
    calls_mutex = Mutex.new
    extract_calls = 0
    fake_gemini = Object.new
    fake_gemini.define_singleton_method(:extract) do |*_args, **_kwargs|
      calls_mutex.synchronize { extract_calls += 1 }
      entered << true
      release.pop
      { "newsletter_title" => "Race", "events" => [] }
    end
    race_pipeline = build_pipeline(gemini_client: fake_gemini)
    threads = Array.new(2) do
      Thread.new do
        race_pipeline.ingest(sample_html, source_url: source_url)
      rescue StandardError => e
        e
      end
    end

    Timeout.timeout(5) { entered.pop }
    sleep 0.3
    release << true
    release << true
    results = threads.map(&:value)

    expect(results).to all(be_a(Hash))
    expect(calls_mutex.synchronize { extract_calls }).to eq(1)
    expect(results.map { |r| r[:cached] }).to contain_exactly(false, true)
  end

  it "mints the waiter's deadline before the SHA lock so the lock wait consumes its budget" do
    now = 0.0
    clock = -> { now }
    entered = Queue.new
    release = Queue.new
    calls_mutex = Mutex.new
    extract_calls = 0
    waiter_deadline = nil
    fake_gemini = Object.new
    fake_gemini.define_singleton_method(:extract) do |_text, **kwargs|
      first_call = calls_mutex.synchronize do
        extract_calls += 1
      end
      if first_call == 1
        entered << true
        release.pop
        raise SchoolBell::Extraction::ExtractionError, "winner failed"
      end

      waiter_deadline = kwargs[:deadline]
      { "newsletter_title" => "Waiter", "events" => [] }
    end
    waiter_pipeline = build_pipeline(gemini_client: fake_gemini, clock: clock)
    ingest_in_thread = lambda do
      Thread.new do
        waiter_pipeline.ingest(sample_html, source_url: source_url)
      rescue StandardError => e
        e
      end
    end

    winner = ingest_in_thread.call
    Timeout.timeout(5) { entered.pop }
    waiter = ingest_in_thread.call
    sleep 0.3
    now = 40.0
    release << true
    winner_result = winner.value
    waiter_result = waiter.value

    expect(winner_result).to be_a(SchoolBell::Extraction::ExtractionError)
    expect(waiter_result[:cached]).to be(false)
    expect(waiter_result[:newsletter][:status]).to eq("ok")
    expect(waiter_deadline).to eq(50.0)
  end

  it "re-extracts a stale ok newsletter whose notices and routines have all expired" do
    seed_newsletter(status: "ok", title: "Old", parsed_at: stale_parsed_at)
    stub_gemini(title: "Term 4 Week 9")

    result = pipeline.ingest(sample_html, source_url: source_url)
    expect(result[:cached]).to be(false)
    expect(result[:newsletter][:status]).to eq("ok")
  end

  it "keeps a recent empty ok newsletter cached without re-extracting" do
    seed_newsletter(status: "ok", title: "Recent Empty", parsed_at: recent_parsed_at)
    expect(gemini_client).not_to receive(:extract)

    expect(pipeline.ingest(sample_html, source_url: source_url)[:cached]).to be(true)
  end

  it "keeps a stale ok newsletter cached when only merged survivors remain" do
    seed_newsletter(status: "ok", title: "Merged Only", parsed_at: stale_parsed_at)
    repo.upsert_notice("fp-merged-only", { title: "Merged Event", start_date: "2026-08-21", all_day: true,
                                           year_groups: ["Year 3"], newsletter_sha256: sample_sha256,
                                           status: "merged", confidence: 0.9 })
    expect(gemini_client).not_to receive(:extract)

    expect(pipeline.ingest(sample_html, source_url: source_url)[:cached]).to be(true)
  end

  it "treats string and Date parsed_at values when deciding cache staleness" do
    seed_newsletter(status: "ok", title: "String Stale", parsed_at: stale_parsed_at.iso8601)
    stub_gemini(title: "Term 4 Week 9")
    expect(pipeline.ingest(sample_html, source_url: source_url)[:cached]).to be(false)

    other_html = "<html><body><p>Other newsletter body text</p></body></html>"
    other_sha = html_extractor.extract!(other_html, source_url: source_url)[:sha256]
    seed_newsletter(status: "ok", title: "Date Recent", parsed_at: Date.today, sha256: other_sha)
    expect(pipeline.ingest(other_html, source_url: source_url)[:cached]).to be(true)
  end

  it "re-extracts an ok newsletter with no parsed_at and no surviving items" do
    seed_newsletter(status: "ok", title: "Undated Empty")
    stub_gemini(title: "Term 4 Week 9")

    expect(pipeline.ingest(sample_html, source_url: source_url)[:cached]).to be(false)
  end

  it "uses final_url only as the extractor base and persists the original source_url" do
    html = <<~HTML
      <html><body>
        <img src="https://school.example.edu.au/flyers/apex.webp" width="800" height="600">
        <img src="/flyers/relative.webp" width="800" height="600">
        <p>Upcoming events</p>
      </body></html>
    HTML
    fetched = []
    allow(url_fetcher).to receive(:fetch_image) do |img_url, **_options|
      fetched << img_url
      { mime_type: "image/webp", data: "img".b }
    end
    stub_gemini(title: "Redirected")

    result = pipeline.ingest(html, source_url: "https://www.school.example.edu.au/enews",
                                   final_url: "https://school.example.edu.au/enews")
    expect(fetched).to contain_exactly("https://school.example.edu.au/flyers/apex.webp",
                                       "https://school.example.edu.au/flyers/relative.webp")
    expect(result[:newsletter][:source_url]).to eq("https://www.school.example.edu.au/enews")
  end
end
