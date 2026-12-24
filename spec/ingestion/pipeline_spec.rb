# frozen_string_literal: true

require "spec_helper"
require "timeout"
require_relative "../support/pipeline_context"

RSpec.describe SchoolBell::Ingestion::Pipeline do
  include_context "with an ingestion pipeline"

  it "extracts, sanitizes, and persists newsletter and notices, then serves from cache on repeat" do
    expect(extraction_client).to receive(:extract).once.and_return(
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
    stub_extraction(title: "Term 4 Week 9", newsletter_date: printed)

    first = pipeline.ingest(sample_html, source_url: source_url)
    expect(first[:newsletter][:newsletter_date]).to eq(printed)

    seed_newsletter(status: "failed", title: "x")
    stub_extraction(title: "Term 4 Week 9", newsletter_date: "not-a-date")

    retried = pipeline.ingest(sample_html, source_url: source_url, force_retry: true)
    expect(retried[:newsletter][:newsletter_date])
      .to match(/\A\d{4}-\d{2}-\d{2}\z/)
    expect(retried[:newsletter][:newsletter_date])
      .to be_between((Time.now.getlocal.to_date - 1).iso8601, (Time.now.getlocal.to_date + 1).iso8601)
  end

  it "persists the captured h1 heading and its parsed date on ok saves" do
    allow(Date).to receive(:today).and_return(Date.new(2026, 12, 3))
    stub_extraction(title: "Term 4 Week 9")

    result = pipeline.ingest(sample_html, source_url: source_url)

    expect(result[:newsletter][:newsletter_heading]).to eq("Newsletter 8th December, Term 4 Week 9")
    expect(result[:newsletter][:newsletter_heading_date]).to eq("2026-12-08")
  end

  it "reads yearless dates from the printed heading date, not the day of the scan" do
    allow(Date).to receive(:today).and_return(Date.new(2027, 1, 12))
    payload = {
      "newsletter_title" => "School News",
      "events" => [book_week_event.merge("title" => "Carols", "start_date" => "2026-12-10",
                                         "source_quote" => "Carols on 10 December")]
    }
    expect(extraction_client).to receive(:extract).with(anything, hash_including(issue_date: "2026-12-08"))
                                                  .and_return(payload)

    result = pipeline.ingest(sample_html, source_url: source_url)

    expect(result[:notices].first[:start_date]).to eq("2026-12-10")
  end

  it "lets the next newsletter correct one whose heading names an event still to come" do
    scans = { Date.new(2026, 11, 16) => ["School News - Presentation Day 11 December", "Theatre"],
              Date.new(2026, 12, 9) => ["Newsletter 9th December", "Library"] }

    shown = scans.map do |day, (heading, place)|
      allow(Date).to receive(:today).and_return(day)
      stub_extraction(title: "News", events: [book_week_event.merge("start_date" => "2026-12-11", "location" => place)])
      html = "<html><body><h1>#{heading}</h1><p>#{place}</p></body></html>"
      pipeline.ingest(html, source_url: source_url)[:notices].first[:location]
    end

    expect(shown).to eq(%w[Theatre Library])
  end

  it "records which newsletter each mention came from" do
    reminder = book_week_event.merge("source_quote" => "Remember your costume for Book Week")
    expect(extraction_client).to receive(:extract).and_return("newsletter_title" => "School News",
                                                              "events" => [book_week_event, reminder])

    result = pipeline.ingest(sample_html, source_url: source_url)

    mentions = result[:notices].first[:mentions]
    expect(mentions.size).to eq(2)
    expect(mentions).to all(include(newsletter_sha256: result[:newsletter][:sha256]))
  end

  it "persists the captured heading and parsed date on failed saves" do
    allow(Date).to receive(:today).and_return(Date.new(2026, 12, 3))
    allow(extraction_client).to receive(:extract)
      .and_raise(SchoolBell::Extraction::ExtractionError, "OpenRouter timeout")

    expect { pipeline.ingest(sample_html, source_url: source_url) }
      .to raise_error(SchoolBell::Extraction::ExtractionError)

    record = failed_newsletter_record
    expect(record[:newsletter_heading]).to eq("Newsletter 8th December, Term 4 Week 9")
    expect(record[:newsletter_heading_date]).to eq("2026-12-08")
  end

  it "clears heading fields when the same cleaned text re-ingests without an h1" do
    stub_extraction(title: "Term 4 Week 9")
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
    expect(extraction_client).not_to receive(:extract)

    result = pipeline.ingest(sample_html, source_url: source_url)

    expect(result[:cached]).to be(true)
    expect(repo.get_newsletter(sample_sha256)[:newsletter_heading]).to be_nil
    expect(repo.get_newsletter(sample_sha256)[:newsletter_heading_date]).to be_nil
  end

  it "marks the newsletter failed and re-raises on extraction errors" do
    expect(extraction_client).to receive(:extract)
      .and_raise(SchoolBell::Extraction::ExtractionError, "OpenRouter timeout")

    expect do
      pipeline.ingest(sample_html, source_url: source_url)
    end.to raise_error(SchoolBell::Extraction::ExtractionError, "OpenRouter timeout")

    record = failed_newsletter_record
    expect(record[:status]).to eq("failed")
    expect(record[:error_reason]).to eq("OpenRouter timeout")
  end

  it "ignores UrlFetchError when fetching candidate images" do
    allow(url_fetcher).to receive(:fetch_image).and_raise(SchoolBell::Ingestion::UrlFetchError, "404")
    expected_options = hash_including(images: [], deadline: kind_of(Numeric))
    expect(extraction_client).to receive(:extract).with(anything, expected_options).and_return(
      "newsletter_title" => "No Images",
      "events" => []
    )

    result = pipeline.ingest(sample_html, source_url: source_url)
    expect(result[:cached]).to be(false)
    expect(result[:newsletter][:status]).to eq("ok")
  end

  it "re-runs extraction when force_retry is true even if cached" do
    expect(extraction_client).to receive(:extract).twice.and_return(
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
    allow(extraction_client).to receive(:extract).and_return(event_payload)

    first = pipeline.ingest(sample_html, source_url: source_url)
    fp = first[:notices].first[:fingerprint]
    repo.update_notice_sync(fp, status: "approved", cal_event_id: "gcal-keep", sync_status: "synced")

    retried = pipeline.ingest(sample_html, source_url: source_url, force_retry: true)
    notice = retried[:notices].first
    expect(notice[:status]).to eq("approved")
    expect(notice[:sync_status]).to eq("synced")
    expect(notice[:cal_event_id]).to eq("gcal-keep")
  end

  # Inject the clock rather than stubbing Process: the browser specs' web server
  # runs in this process, and a stubbed clock crashes it.
  it "stops fetching candidate images once the aggregate wall-clock budget is spent" do
    ticks = [0.0, 0.0, 20.0]
    clock_pipeline = build_pipeline(clock: -> { ticks.one? ? ticks.first : ticks.shift })
    expect(url_fetcher).not_to receive(:fetch_image)
    expected_options = hash_including(images: [], deadline: kind_of(Numeric))
    expect(extraction_client).to receive(:extract).with(anything, expected_options).and_return(
      "newsletter_title" => "Injected Clock",
      "events" => []
    )

    result = clock_pipeline.ingest(sample_html, source_url: source_url)
    expect(result[:newsletter][:status]).to eq("ok")
  end

  it "logs auto-dropped items and skips persisting them" do
    logger = instance_double(SchoolBell::Security::LogRedactor)
    matcher = instance_double(SchoolBell::Dedup::DuplicateMatcher)
    logged_pipeline = build_pipeline(
      model_name: "gemini-3.5-flash-lite", duplicate_matcher: matcher, logger: logger
    )
    allow(extraction_client).to receive(:extract).and_return(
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
    matcher = instance_double(SchoolBell::Dedup::DuplicateMatcher)
    raising_pipeline = build_pipeline(duplicate_matcher: matcher, logger: logger)
    allow(extraction_client).to receive(:extract).and_return(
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
    allow(extraction_client).to receive(:extract).and_return(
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

  it "shares one deadline across image fetches and extraction and records failure" do
    now = 0.0
    clock_pipeline = build_pipeline(clock: -> { now })
    expect(url_fetcher).to receive(:fetch_image).with(anything, deadline: kind_of(Numeric)) do
      now = 60.0
      raise SchoolBell::Ingestion::UrlFetchError, "timeout"
    end
    expect(extraction_client).to receive(:extract) do |_text, images:, deadline:, **|
      expect(images).to eq([])
      # Reading stops 10 seconds early, to leave time to save.
      expect(deadline).to eq(40.0)
      raise SchoolBell::Extraction::ExtractionError, "Newsletter ingestion exceeded total time budget"
    end

    expect { clock_pipeline.ingest(sample_html, source_url: source_url) }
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
    matcher = instance_double(SchoolBell::Dedup::DuplicateMatcher)
    failing_pipeline = build_pipeline(duplicate_matcher: matcher)
    stub_extraction(title: "Term 4 Week 9")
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
      .to raise_error(SchoolBell::Extraction::ExtractionError, "OpenRouter timeout")
    expect(logger).to have_received(:warn).with(hash_including(event: "newsletter_mark_failed_failed"))
  end

  it "surfaces the original error when marking failed also fails and no logger is configured" do
    failing_pipeline = stub_mark_failed_failure(logger: nil)

    expect { failing_pipeline.ingest(sample_html, source_url: source_url) }
      .to raise_error(SchoolBell::Extraction::ExtractionError, "OpenRouter timeout")
  end

  it "still surfaces the original error when failure logging itself raises" do
    logger = instance_double(SchoolBell::Security::LogRedactor)
    allow(logger).to receive(:warn).and_raise(RuntimeError, "logger boom")
    failing_pipeline = stub_mark_failed_failure(logger: logger)

    expect { failing_pipeline.ingest(sample_html, source_url: source_url) }
      .to raise_error(SchoolBell::Extraction::ExtractionError, "OpenRouter timeout")
  end

  it "stops persisting at the deadline, marks failed, and attempts no upserts" do
    matcher = instance_double(SchoolBell::Dedup::DuplicateMatcher)
    deadline_pipeline = build_pipeline(duplicate_matcher: matcher)
    stub_extraction(title: "Term 4 Week 9")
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

  it "leaves time to save the events when the duplicate check is slow" do
    now = 0.0
    clock = -> { now }
    decisions = instance_double(SchoolBell::Extraction::OpenRouterDecisionsClient)
    allow(decisions).to receive(:decide) do |deadline:, **|
      now = deadline
      raise SchoolBell::Extraction::DecisionError, "timed out"
    end
    matcher = SchoolBell::Dedup::DuplicateMatcher.new(decisions_client: decisions, clock: clock)
    stub_extraction(title: "Term 4 Week 9", events: [book_week_event])

    result = build_pipeline(duplicate_matcher: matcher, clock: clock).ingest(sample_html, source_url: source_url)

    expect(result[:newsletter][:status]).to eq("ok")
    expect(result[:notices].size).to eq(1)
  end

  it "runs only one extraction for concurrent identical ingests and caches the second" do
    entered = Queue.new
    release = Queue.new
    calls_mutex = Mutex.new
    extract_calls = 0
    fake_client = Object.new
    fake_client.define_singleton_method(:extract) do |*_args, **_kwargs|
      calls_mutex.synchronize { extract_calls += 1 }
      entered << true
      release.pop
      { "newsletter_title" => "Race", "events" => [] }
    end
    race_pipeline = build_pipeline(extraction_client: fake_client)
    threads = Array.new(2) do
      Thread.new do
        race_pipeline.ingest(sample_html, source_url: source_url)
      rescue StandardError => e
        e
      end
    end

    Timeout.timeout(5) { entered.pop }
    wait_for_both(race_pipeline)
    release << true
    release << true
    results = threads.map(&:value)

    expect(results).to all(be_a(Hash))
    expect(calls_mutex.synchronize { extract_calls }).to eq(1)
    expect(results.map { |r| r[:cached] }).to contain_exactly(false, true)
  end

  it "shares one scan between two rescans of the same page, so the slower one can't mark it failed" do
    seed_newsletter(status: "ok", title: "Term 4 Week 9")
    waiting = Queue.new
    calls = 0
    gemini = Object.new
    gemini.define_singleton_method(:extract) do |*_args, **_kwargs|
      calls += 1
      raise SchoolBell::Extraction::ExtractionError, "Gemini API request timed out" if calls > 1

      waiting.pop
      { "newsletter_title" => "Term 4 Week 9", "events" => [] }
    end
    pipeline = build_pipeline(extraction_client: gemini)
    rescans = Array.new(2) do
      Thread.new { pipeline.ingest(sample_html, source_url: source_url, force_retry: true) }
    end
    wait_for_both(pipeline)
    waiting << true

    expect(rescans.map { |rescan| rescan.value[:newsletter][:status] }).to eq(%w[ok ok])
    expect(calls).to eq(1)
    expect(pipeline.instance_variable_get(:@sha_locks)).to be_empty
  end

  it "scans again when the page changed while another rescan of the same newsletter was running" do
    clicked = seed_newsletter(status: "ok", title: "Term 4 Week 9")
    waiting = Queue.new
    texts = []
    gemini = Object.new
    gemini.define_singleton_method(:extract) do |text, **_kwargs|
      waiting.pop if texts.empty?
      texts << text
      { "newsletter_title" => "Term 4 Week 9", "events" => [] }
    end
    pipeline = build_pipeline(extraction_client: gemini)
    pages = [sample_html, sample_html.sub("</body>", "<p>One more notice about the carnival.</p></body>")]
    rescans = pages.map do |page|
      Thread.new { pipeline.ingest(page, source_url: source_url, force_retry: true, previous_sha256: clicked) }
    end
    wait_for_both(pipeline)
    waiting << true
    rescans.each(&:value)

    expect(texts.count { |text| text.include?("One more notice") }).to eq(1)
    expect(texts.size).to eq(2)
  end

  def wait_for_both(pipeline)
    locks = pipeline.instance_variable_get(:@sha_locks)
    Timeout.timeout(5) { sleep 0.01 until locks.values.any? { |lock| lock[:refs] == 2 } }
  end

  it "mints the waiter's deadline before the SHA lock so the lock wait consumes its budget" do
    now = 0.0
    clock = -> { now }
    entered = Queue.new
    release = Queue.new
    calls_mutex = Mutex.new
    extract_calls = 0
    waiter_deadline = nil
    fake_client = Object.new
    fake_client.define_singleton_method(:extract) do |_text, **kwargs|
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
    waiter_pipeline = build_pipeline(extraction_client: fake_client, clock: clock)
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
    wait_for_both(waiter_pipeline)
    now = 40.0
    release << true
    winner_result = winner.value
    waiter_result = waiter.value

    expect(winner_result).to be_a(SchoolBell::Extraction::ExtractionError)
    expect(waiter_result[:cached]).to be(false)
    expect(waiter_result[:newsletter][:status]).to eq("ok")
    expect(waiter_deadline).to eq(40.0)
  end

  it "re-extracts a stale ok newsletter whose notices and routines have all expired" do
    seed_newsletter(status: "ok", title: "Old", parsed_at: stale_parsed_at)
    stub_extraction(title: "Term 4 Week 9")

    result = pipeline.ingest(sample_html, source_url: source_url)
    expect(result[:cached]).to be(false)
    expect(result[:newsletter][:status]).to eq("ok")
  end

  it "keeps a recent empty ok newsletter cached without re-extracting" do
    seed_newsletter(status: "ok", title: "Recent Empty", parsed_at: recent_parsed_at)
    expect(extraction_client).not_to receive(:extract)

    expect(pipeline.ingest(sample_html, source_url: source_url)[:cached]).to be(true)
  end

  it "keeps a stale ok newsletter cached when only merged survivors remain" do
    seed_newsletter(status: "ok", title: "Merged Only", parsed_at: stale_parsed_at)
    repo.upsert_notice("fp-merged-only", { title: "Merged Event", start_date: "2026-08-21", all_day: true,
                                           year_groups: ["Year 3"], newsletter_sha256: sample_sha256,
                                           status: "merged", confidence: 0.9 })
    expect(extraction_client).not_to receive(:extract)

    expect(pipeline.ingest(sample_html, source_url: source_url)[:cached]).to be(true)
  end

  it "treats string and Date parsed_at values when deciding cache staleness" do
    seed_newsletter(status: "ok", title: "String Stale", parsed_at: stale_parsed_at.iso8601)
    stub_extraction(title: "Term 4 Week 9")
    expect(pipeline.ingest(sample_html, source_url: source_url)[:cached]).to be(false)

    other_html = "<html><body><p>Other newsletter body text</p></body></html>"
    other_sha = html_extractor.extract!(other_html, source_url: source_url)[:sha256]
    seed_newsletter(status: "ok", title: "Date Recent", parsed_at: Date.today, sha256: other_sha)
    expect(pipeline.ingest(other_html, source_url: source_url)[:cached]).to be(true)
  end

  it "re-extracts an ok newsletter with no parsed_at and no surviving items" do
    seed_newsletter(status: "ok", title: "Undated Empty")
    stub_extraction(title: "Term 4 Week 9")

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
    stub_extraction(title: "Redirected")

    result = pipeline.ingest(html, source_url: "https://www.school.example.edu.au/enews",
                                   final_url: "https://school.example.edu.au/enews")
    expect(fetched).to contain_exactly("https://school.example.edu.au/flyers/apex.webp",
                                       "https://school.example.edu.au/flyers/relative.webp")
    expect(result[:newsletter][:source_url]).to eq("https://www.school.example.edu.au/enews")
  end

  it "sends the flyer further down the page instead of the logos above it" do
    sizes = { "banner" => [2562, 325], "star" => [129, 123], "book" => [125, 123], "smile" => [124, 117],
              "sport" => [1920, 1440], "showcase" => [456, 642] }
    pngs = sizes.transform_values { |size| "\x89PNG\r\n\x1A\n".b + [13, "IHDR", *size].pack("Na4N2") }
    allow(url_fetcher).to receive(:fetch_image) do |img_url, **_options|
      { mime_type: "image/png", data: pngs.fetch(File.basename(img_url, ".png")) }
    end
    sent = nil
    allow(extraction_client).to receive(:extract) do |_text, images:, **|
      sent = images.map { |image| pngs.key(image[:data]) }
      { "newsletter_title" => "Term 4 Week 7", "events" => [] }
    end

    tags = sizes.keys.map { |name| %(<img src="/images/#{name}.png">) }
    pipeline.ingest("<html><body>#{tags.join}<p>Upcoming events</p></body></html>", source_url: source_url)

    expect(sent).to eq(%w[sport showcase])
  end

  describe "after a parent merged cards" do
    let(:carnival) { book_week_event.merge("title" => "Sports Carnival", "deadline" => "2026-08-14") }
    let(:kept) { carnival.merge("start_time" => "09:00", "location" => "North Oval") }
    let(:other) { carnival.merge("start_time" => "11:00", "location" => "School oval") }

    def scan(week, *events)
      stub_extraction(title: "Term 3 Week #{week} 2026", events: events)
      pipeline.ingest("<html><body><h1>Newsletter</h1><p>Week #{week}</p></body></html>", source_url: source_url)
      repo.list_notices
    end

    # Merges the first event into the second, then that one into the third.
    def merge_in_turn(*events)
      ids = scan(4, *events).to_h { |notice| [notice.values_at(:title, :start_time), notice[:fingerprint]] }
      ids.values_at(*events.map { |item| item.values_at("title", "start_time") }).each_cons(2) do |merged, into|
        repo.merge_notices_batch([merged], into, field_overrides: { location: repo.get_notice(into)[:location] })
      end
    end

    it "keeps the time and place the parent chose when the next issue repeats the other card" do
      merge_in_turn(other, kept)
      expect(scan(5, other)).to contain_exactly(include(start_time: "09:00", location: "North Oval"))
    end

    it "still takes a due date that a later issue corrects" do
      merge_in_turn(other, kept)
      expect(scan(5, other.merge("deadline" => "2026-08-07")))
        .to contain_exactly(include(start_time: "09:00", location: "North Oval", deadline: "2026-08-07"))
    end

    it "keeps what the parent chose in the second of two merges" do
      morning = other.merge("title" => "Athletics Morning")
      merge_in_turn(morning, other.merge("title" => "Whole School Sports Day"), kept)
      expect(scan(5, morning)).to contain_exactly(include(start_time: "09:00", location: "North Oval"))
    end
  end
end
