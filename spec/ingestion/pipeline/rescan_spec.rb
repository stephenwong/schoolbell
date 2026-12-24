# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/pipeline_context"

RSpec.describe SchoolBell::Ingestion::Pipeline do
  include_context "with an ingestion pipeline"

  describe "BL-025 pinned rescan/retry and sibling reconciliation" do
    def modified_html
      "<html><body><h1>Newsletter 8th December, Term 4 Week 9</h1><p>Body text here</p>" \
        "<p>Extra paragraph changes the cleaned text</p></body></html>"
    end

    def content_sha_for(html)
      html_extractor.extract!(html, source_url: source_url)[:sha256]
    end

    def first_ingest_with_event(ingesting_pipeline = pipeline)
      allow(extraction_client).to receive(:extract).and_return(
        "newsletter_title" => "Term 4 Week 9", "events" => [book_week_event], "routines" => []
      )
      ingesting_pipeline.ingest(sample_html, source_url: source_url)
    end

    def stub_same_event_extraction
      allow(extraction_client).to receive(:extract).and_return(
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
      allow(extraction_client).to receive(:extract).and_return(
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
      allow(extraction_client).to receive(:extract)
        .and_raise(SchoolBell::Extraction::ExtractionError, "OpenRouter timeout")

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
      repo.save_newsletter(undated_sha, source_url: source_url, status: "ok", newsletter_heading: "School eNews",
                                        parsed_at: Time.iso8601("#{heading_date}T01:00:00Z"))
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

    context "when the link now serves a different issue" do
      let(:week8_html) { issue_html("Newsletter 1st December, Term 4 Week 8", "Athletics carnival news") }
      let(:week9_html) { issue_html("Newsletter 8th December, Term 4 Week 9", "Presentation day news") }
      let(:week8_event) { book_week_event.merge("title" => "Athletics Carnival", "start_date" => "2026-12-03") }
      let(:week9_event) { book_week_event.merge("title" => "Presentation Day", "start_date" => "2026-12-10") }

      def issue_html(heading, body)
        "<html><body><h1>#{heading}</h1><p>#{body}</p></body></html>"
      end

      def scan(html, event, **)
        allow(extraction_client).to receive(:extract).and_return(
          "newsletter_title" => "News", "events" => [event], "routines" => []
        )
        pipeline.ingest(html, source_url: source_url, **)
      end

      it "saves the new issue on its own and keeps the clicked row and its events" do
        week8_sha = scan(week8_html, week8_event)[:newsletter][:sha256]

        result = scan(week9_html, week9_event, force_retry: true, previous_sha256: week8_sha)

        expect(result[:newsletter][:sha256]).to eq(content_sha_for(week9_html))
        expect(repo.get_newsletter(week8_sha)[:newsletter_heading]).to include("Week 8")
        expect(repo.list_notices(newsletter_sha256: week8_sha).map { |n| n[:title] }).to eq(["Athletics Carnival"])
        expect(repo.list_notices(newsletter_sha256: result[:newsletter][:sha256]).map { |n| n[:title] })
          .to eq(["Presentation Day"])
      end

      # The date in 1<sup>st</sup> December could not always be read, and was saved as blank.
      it "keeps a clicked row that was saved before its heading date could be read" do
        week8_sha = scan(issue_html("Newsletter 1<sup>st</sup> December 2026", "Athletics carnival news"),
                         week8_event)[:newsletter][:sha256]
        repo.save_newsletter(week8_sha, newsletter_heading_date: nil)

        scan(issue_html("Newsletter 8<sup>th</sup> December 2026", "Presentation day news"), week9_event,
             force_retry: true, previous_sha256: week8_sha)

        expect(repo.list_newsletters.map { |n| n[:newsletter_heading_date] })
          .to contain_exactly("2026-12-01", "2026-12-08")
      end

      it "updates the saved copy of that issue instead of deleting it or adding another" do
        week8_sha = scan(week8_html, week8_event)[:newsletter][:sha256]
        week9_sha = scan(week9_html, week9_event)[:newsletter][:sha256]
        edited = issue_html("Newsletter 8th December, Term 4 Week 9", "Presentation day news, updated")

        result = scan(edited, week9_event, force_retry: true, previous_sha256: week8_sha)

        expect(result[:newsletter][:sha256]).to eq(week9_sha)
        expect(repo.list_newsletters.map { |n| n[:sha256] }).to contain_exactly(week8_sha, week9_sha)
        expect(repo.get_newsletter(week8_sha)[:newsletter_heading]).to include("Week 8")
      end

      it "keeps the saved copy's own link" do
        own_link = "https://school.example.edu.au/enews?nid=42"
        week8_sha = scan(week8_html, week8_event)[:newsletter][:sha256]
        week9_sha = scan(week9_html, week9_event)[:newsletter][:sha256]
        repo.save_newsletter(week9_sha, source_url: own_link)

        result = scan(week9_html, week9_event, force_retry: true, previous_sha256: week8_sha)

        expect(result[:newsletter]).to include(sha256: week9_sha, source_url: own_link)
      end

      it "keeps two issues whose headings print no date, even when both were scanned in one week" do
        week8_sha = scan(issue_html("Week 8 eNews", "Athletics carnival news"), week8_event)[:newsletter][:sha256]
        week9_html = issue_html("Week 9 eNews", "Presentation day news")
        week9_sha = scan(week9_html, week9_event)[:newsletter][:sha256]

        scan(week9_html, week9_event, force_retry: true, previous_sha256: week9_sha)

        expect(repo.list_newsletters.map { |n| n[:sha256] }).to contain_exactly(week8_sha, week9_sha)
        expect(repo.list_notices(newsletter_sha256: week8_sha).map { |n| n[:title] }).to eq(["Athletics Carnival"])
      end

      it "keeps a dated issue when an undated one scanned in the same week is rescanned" do
        allow(Date).to receive(:today).and_return(Date.new(2026, 12, 9))
        undated_html = issue_html("Week 8 eNews", "Athletics carnival news")
        undated_sha = scan(undated_html, week8_event)[:newsletter][:sha256]
        dated_sha = scan(week9_html, week9_event)[:newsletter][:sha256]

        scan(undated_html, week8_event, force_retry: true, previous_sha256: undated_sha)

        expect(repo.list_newsletters.map { |n| n[:sha256] }).to contain_exactly(undated_sha, dated_sha)
      end

      it "leaves the clicked row alone when reading the new issue fails" do
        week8_sha = scan(week8_html, week8_event)[:newsletter][:sha256]
        allow(extraction_client).to receive(:extract).and_raise(SchoolBell::Extraction::ExtractionError,
                                                                "OpenRouter timeout")

        expect { pipeline.ingest(week9_html, source_url: source_url, force_retry: true, previous_sha256: week8_sha) }
          .to raise_error(SchoolBell::Extraction::ExtractionError)

        expect(repo.get_newsletter(week8_sha)[:status]).to eq("ok")
      end

      it "leaves the saved copy of the new issue alone too when reading it fails" do
        week8_sha = scan(week8_html, week8_event)[:newsletter][:sha256]
        week9_sha = scan(week9_html, week9_event)[:newsletter][:sha256]
        allow(extraction_client).to receive(:extract).and_raise(SchoolBell::Extraction::ExtractionError,
                                                                "OpenRouter timeout")

        expect { pipeline.ingest(week9_html, source_url: source_url, force_retry: true, previous_sha256: week8_sha) }
          .to raise_error(SchoolBell::Extraction::ExtractionError)

        expect(repo.list_newsletters.to_h { |n| [n[:sha256], n[:status]] })
          .to eq(week8_sha => "ok", week9_sha => "ok")
      end

      it "leaves the saved copy alone when it fails after extraction but before the first save" do
        week8_sha = scan(week8_html, week8_event)[:newsletter][:sha256]
        week9_sha = scan(week9_html, week9_event)[:newsletter][:sha256]
        rescan = -> { scan(week9_html, week9_event, force_retry: true, previous_sha256: week8_sha) }

        allow(pipeline).to receive(:check_persist_deadline!)
          .and_raise(SchoolBell::Extraction::ExtractionError, "out of time")
        expect(&rescan).to raise_error(SchoolBell::Extraction::ExtractionError, "out of time")
        expect(repo.get_newsletter(week9_sha)[:status]).to eq("ok")

        allow(repo).to receive(:list_notices).and_raise(RuntimeError, "read failed")
        expect(&rescan).to raise_error(RuntimeError, "read failed")
        expect(repo.get_newsletter(week9_sha)[:status]).to eq("ok")
      end

      it "marks the saved copy failed when saving its new items stops part-way" do
        week8_sha = scan(week8_html, week8_event)[:newsletter][:sha256]
        week9_sha = scan(week9_html, week9_event)[:newsletter][:sha256]
        allow(repo).to receive(:upsert_notice).and_raise(RuntimeError, "write failed")

        expect { scan(week9_html, week9_event, force_retry: true, previous_sha256: week8_sha) }
          .to raise_error(RuntimeError, "write failed")

        expect(repo.get_newsletter(week9_sha)[:status]).to eq("failed")
        expect(repo.get_newsletter(week8_sha)[:status]).to eq("ok")
      end

      def seed_first_scanned(sha, on:, **attrs)
        repo.save_newsletter(sha, source_url: source_url, status: "ok", **attrs)
        store["test_newsletters"][sha][:created_at] = on
      end

      it "still updates the clicked row for an old issue whose heading prints no year" do
        old_sha = "a" * 64
        seed_first_scanned(old_sha, on: Time.utc(2025, 12, 10, 3),
                                    newsletter_heading: "Newsletter 8th December, Term 4 Week 9",
                                    newsletter_heading_date: "2025-12-08")

        result = scan(week9_html, week9_event, force_retry: true, previous_sha256: old_sha)

        expect(result[:newsletter]).to include(sha256: old_sha, newsletter_heading_date: "2025-12-08")
        expect(extraction_client).to have_received(:extract).with(anything, hash_including(issue_date: "2025-12-08"))
      end

      # An issue scanned before its printed date used to be saved a year too early.
      it "corrects the year of an issue that was first scanned just before its printed date" do
        ["Newsletter 8th December, Term 4 Week 9", "Week 9: 8 December - 11 December 2026"].each do |heading|
          seed_first_scanned("a" * 64, on: Time.utc(2026, 11, 29, 3), newsletter_heading: heading,
                                       newsletter_heading_date: "2025-12-08")

          result = scan(issue_html(heading, "Presentation day news"), week9_event,
                        force_retry: true, previous_sha256: "a" * 64)

          expect(result[:newsletter][:newsletter_heading_date]).to eq("2026-12-08")
          expect(extraction_client).to have_received(:extract)
            .with(anything, hash_including(issue_date: "2026-12-08")).at_least(:once)
        end
      end

      it "still updates the clicked row when its issue date was never read" do
        undated_sha = "a" * 64
        repo.save_newsletter(undated_sha, source_url: source_url, status: "ok", newsletter_title: "News")

        result = scan(week9_html, week9_event, force_retry: true, previous_sha256: undated_sha)

        expect(result[:newsletter][:sha256]).to eq(undated_sha)
      end
    end

    # Moving a large duplicate's items can take ten seconds, and the page gives up at 60.
    it "leaves the duplicate for the next Rescan when little time is left" do
      io = StringIO.new
      real_pipeline = build_pipeline(logger: SchoolBell::Security::LogRedactor.new(io: io))
      first = first_ingest_with_event
      keeper_sha = first[:newsletter][:sha256]
      sibling_sha = "b" * 64
      seed_sibling(sha: sibling_sha, source: source_url,
                   heading_date: first[:newsletter][:newsletter_heading_date])
      expired = { value: false }
      clock = -> { expired[:value] ? 45.0 : 0.0 }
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
end
