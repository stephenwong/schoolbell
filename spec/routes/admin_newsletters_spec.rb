# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/schoolzine_fixture"

RSpec.describe "SchoolBell /newsletters" do
  include_context "rack app with fake deps"
  include SchoolzineFixture

  let(:sample_html) { read_schoolzine_fixture }

  it "pins the newsletters riso card CSS rules that markup alone cannot prove (BL-030)" do
    css = File.read(File.expand_path("../../public/css/newsletters.css", __dir__))

    expect(css).to include(".nl-card {")
    expect(css).to include(".nl-tile-top")
    expect(css).to include(".nl-expand-pill")
    expect(css).to include(".nl-item.is-not-counted .newsletter-item-link")
    expect(css).to include(".nl-card.is-target-highlight")
    expect(css).not_to include(".newsletters-table")
    expect(css).not_to include(".table-wrap")
    expect(css).not_to include("min-width: 560px")
    # BL-030 advisory: pin the ≤640px header-grid collapse too.
    expect(css).to include("@media (max-width: 640px)")
    expect(css).to include("grid-template-columns: 56px minmax(0, 1fr);")
  end

  it "keeps tray item names below the newsletter title and the tray background full height (BL-035)" do
    css = File.read(File.expand_path("../../public/css/newsletters.css", __dir__))

    expect(css[/^\.newsletter-item-link \{.*?^\}/m]).to include("font-size: var(--text-md);", "font-weight: 600;")
    expect(css[/^\.nl-item\.is-not-counted \.newsletter-item-link \{.*?^\}/m]).to include("font-weight: 400;")
    expect(css[/^\.nl-tray \{.*?^\}/m]).to include("display: flow-root;")
  end

  context "when authenticated" do
    before do
      sign_in_via_callback(mocks[:oauth])
      allow(mocks[:url_fetcher]).to receive(:fetch_image).and_return(mime_type: "image/webp", data: "img".b)
    end

    it "fetches an HTML eNewsletter, caches by cleaned-text SHA-256 on repeat fetch, and populates /events" do
      url = "https://school.example.edu.au/enews?nid=1"
      expect_url_fetch(url, data: sample_html, times: 2)
      expect(mocks[:extraction_client]).to receive(:extract).once.and_return(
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
      )

      post_with_csrf("/newsletters/fetch", { "url" => "https://school.example.edu.au/enews?nid=1" }, csrf: csrf)

      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/events")

      get "/events"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Book Week Parade")
      expect(last_response.body).to include("From newsletter")

      # Second fetch of same HTML hits cleaned-text SHA-256 cache (Gemini not called again)
      post_with_csrf("/newsletters/fetch", { "url" => "https://school.example.edu.au/enews?nid=1" }, csrf: csrf)
      expect(last_response.status).to eq(302)
    end

    it "threads the final URL after a cross-host redirect into flyer extraction only" do
      original_url = "https://www.school.example.edu.au/enews?nid=99"
      final_url = "https://school.example.edu.au/enews?nid=99"
      fetched_images = []
      allow(mocks[:url_fetcher]).to receive(:fetch_image) do |img_url, **_options|
        fetched_images << img_url
        { mime_type: "image/webp", data: "img".b }
      end
      expect_url_fetch(original_url, data: sample_html, final_url: final_url)
      expect(mocks[:extraction_client]).to receive(:extract).and_return(
        "newsletter_title" => "Term 4 Week 9", "events" => []
      )

      post_with_csrf("/newsletters/fetch", { "url" => original_url }, csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(fetched_images).to include("https://school.example.edu.au/_rimage/media/2/800x0/webp/term4-dates-flyer.webp")

      saved = deps[:repo].list_newsletters.first
      expect(saved[:source_url]).to eq(original_url)
    end

    it "rejects non-HTML content and SSRF URL fetch cleanly with 422" do
      expect_url_fetch("https://school.example.edu.au/bad", data: "not valid html")
      post_with_csrf("/newsletters/fetch", { "url" => "https://school.example.edu.au/bad" }, csrf: csrf)
      expect(last_response.status).to eq(422)

      expect_url_fetch_error("https://169.254.169.254/latest", SchoolBell::Ingestion::UrlFetchError, "Blocked IP")
      post_with_csrf("/newsletters/fetch", { "url" => "https://169.254.169.254/latest" }, csrf: csrf)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("Blocked IP")
    end

    it "opens Newsletters when the address of a refused scan is opened again" do
      ["fetch", "#{"a" * 64}/retry", "#{"a" * 64}/rescan"].each do |path|
        get "/newsletters/#{path}"
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/newsletters")
      end
    end

    it "keeps the pasted link in the box when the scan fails, so it can be tried again" do
      allow(mocks[:url_fetcher]).to receive(:fetch_with_final_url)
        .and_raise(SchoolBell::Ingestion::UrlFetchError, "The page took too long to answer")
      link = "https://school.example.edu.au/news?week=3&page=1"

      post_with_csrf("/newsletters/fetch", { "url" => link }, csrf: csrf)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to match(%r{name="url"[^>]*value="https://school\.example\.edu\.au/news\?week=3&amp;page=1"})
    end

    it "treats an address that is not valid UTF-8 as a bad address" do
      expect_url_fetch_error("", SchoolBell::Ingestion::UrlFetchError, "Invalid URL")
      post_with_csrf("/newsletters/fetch", { "url" => "\xFF" }, csrf: csrf)
      expect(last_response.status).to eq(422)
    end

    it "persists failed extraction and allows manual Retry Extraction on /newsletters" do
      url = "https://school.example.edu.au/enews?nid=2"
      expect_url_fetch(url, data: sample_html, times: 2)
      expect(mocks[:extraction_client]).to receive(:extract)
        .and_raise(SchoolBell::Extraction::ExtractionError, "OpenRouter timeout")

      post_with_csrf("/newsletters/fetch", { "url" => "https://school.example.edu.au/enews?nid=2" }, csrf: csrf)
      expect(last_response.status).to eq(422)

      get "/newsletters"
      expect(last_response.body).to include("Couldn&#39;t read")
      expect(last_response.body).to include("Try Again")

      sha256 = SchoolBell::Ingestion::HtmlExtractor.new.extract!(sample_html)[:sha256]
      expect(mocks[:extraction_client]).to receive(:extract).and_return(
        "newsletter_title" => "Recovered",
        "events" => []
      )
      post_with_csrf("/newsletters/#{sha256}/retry", csrf: csrf)
      expect(last_response.status).to eq(302)
    end

    [
      { description: "returns 404 when retrying an unknown newsletter", sha: "missing-sha" },
      { description: "returns 404 when retrying a valid-format but missing newsletter", sha: "e" * 64 }
    ].each do |row|
      it row[:description] do
        post_with_csrf("/newsletters/#{row[:sha]}/retry", csrf: csrf)
        expect(last_response.status).to eq(404)
      end
    end

    it "returns 422 when retrying a failed newsletter without a source_url" do
      sha = "1" * 64
      deps[:repo].save_newsletter(sha, { status: "failed", error_reason: "timeout" })
      post_with_csrf("/newsletters/#{sha}/retry", csrf: csrf)
      expect(last_response.status).to eq(422)
    end

    it "returns 422 when retrying a failed newsletter hits UrlFetchError" do
      sha = "2" * 64
      deps[:repo].save_newsletter(sha, { source_url: "https://school.test/bad", status: "failed" })
      expect_url_fetch_error("https://school.test/bad", SchoolBell::Ingestion::UrlFetchError, "Blocked")
      post_with_csrf("/newsletters/#{sha}/retry", csrf: csrf)
      expect(last_response.status).to eq(422)
    end

    it "renders a Rescan button for ok newsletters and rescans with force_retry" do
      sha = "3" * 64
      url = "https://school.example.edu.au/enews?nid=3"
      deps[:repo].save_newsletter(sha, { source_url: url, status: "ok", newsletter_title: "Term 4 Week 10" })

      get "/newsletters"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("action=\"/newsletters/#{sha}/rescan\"")
      expect(last_response.body).to include("Rescan")

      expect_url_fetch(url, data: sample_html)
      expect(mocks[:extraction_client]).to receive(:extract).and_return(
        "newsletter_title" => "Rescanned Title",
        "events" => []
      )

      post_with_csrf("/newsletters/#{sha}/rescan", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/events")
      # BL-025: the fetched page's content SHA differs from the seeded row's
      # SHA, so an unpinned rescan would mint a second newsletter document.
      expect(deps[:repo].list_newsletters.size).to eq(1)
      expect(deps[:repo].get_newsletter(sha)[:newsletter_title]).to eq("Rescanned Title")
    end

    [
      { description: "returns 404 when rescanning an invalid newsletter", sha: "not-a-sha" },
      { description: "returns 404 when rescanning a valid-format but missing newsletter", sha: "d" * 64 }
    ].each do |row|
      it row[:description] do
        post_with_csrf("/newsletters/#{row[:sha]}/rescan", csrf: csrf)
        expect(last_response.status).to eq(404)
      end
    end

    it "opens the other issue when the rescanned link now serves a different one" do
      sha = "a" * 64
      other_sha = "b" * 64
      deps[:repo].save_newsletter(sha, source_url: "https://school.example.edu.au/latest", status: "ok")
      allow(mocks[:url_fetcher]).to receive(:fetch_with_final_url)
        .and_return(data: "<html></html>", final_url: "https://school.example.edu.au/latest")
      allow(deps[:ingestion_pipeline]).to receive(:ingest).and_return(newsletter: { sha256: other_sha })

      post_with_csrf("/newsletters/#{sha}/rescan", csrf: csrf)

      expect(last_response.headers["location"]).to end_with("/newsletters#nl-#{other_sha}")
    end

    it "returns 422 when rescanning a newsletter without a source_url" do
      sha = "4" * 64
      deps[:repo].save_newsletter(sha, { status: "ok", newsletter_title: "No URL" })

      post_with_csrf("/newsletters/#{sha}/rescan", csrf: csrf)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("Cannot rescan newsletter without a source URL.")
    end

    it "renders busy-state form attributes and ingest status banner on /newsletters" do
      sha_ok = "5" * 64
      sha_failed = "6" * 64
      url = "https://school.example.edu.au/enews?nid=5"
      deps[:repo].save_newsletter(sha_ok, { source_url: url, status: "ok", newsletter_title: "Term 4 Week 11" })
      deps[:repo].save_newsletter(sha_failed, { source_url: url, status: "failed", error_reason: "timeout" })

      get "/newsletters"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("data-busy-form")
      expect(last_response.body).to include('data-busy-label="Finding events…"')
      expect(last_response.body).to include('data-busy-label="Rescanning…"')
      expect(last_response.body).to include('data-busy-label="Retrying…"')
      expect(last_response.body).to include("data-ingest-status")
    end

    describe "newsletters table rendering" do
      let(:url_new) { "https://school.example.edu.au/enews?nid=10" }
      let(:sha_new) { "a" * 64 }
      let(:sha_dup) { "b" * 64 }
      let(:sha_failed) { "c" * 64 }
      let(:sha_legacy) { "d" * 64 }

      def seed_newsletters_table # rubocop:disable Metrics/AbcSize
        deps[:repo].save_newsletter(sha_new, { source_url: url_new, status: "ok", newsletter_title: "Newest Title",
                                               newsletter_heading: "Newsletter 12th October, Term 4 Week 1",
                                               newsletter_heading_date: "2026-10-12",
                                               newsletter_date: "2026-10-12", parsed_at: Time.utc(2026, 10, 12, 1) })
        deps[:repo].save_newsletter(sha_dup, { source_url: url_new, status: "ok", newsletter_title: "Duplicate Title",
                                               newsletter_heading: "Newsletter 14th October, Term 4 Week 1",
                                               newsletter_heading_date: "2026-10-14",
                                               newsletter_date: "2026-10-14", parsed_at: Time.utc(2026, 10, 14, 1) })
        deps[:repo].save_newsletter(sha_failed, { source_url: url_new, status: "failed",
                                                  newsletter_title: "Failed Title",
                                                  newsletter_date: "2026-10-19", error_reason: "timeout",
                                                  parsed_at: Time.utc(2026, 10, 19, 1) })
        deps[:repo].save_newsletter(sha_legacy, { source_url: "https://school.example.edu.au/enews", status: "ok",
                                                  newsletter_title: "Legacy Title",
                                                  parsed_at: Time.utc(2026, 10, 5, 12, 0) })
        deps[:repo].upsert_notice("fp-new-1", { title: "New Event", start_date: "2026-10-20", all_day: true,
                                                year_groups: ["Year 3"], newsletter_sha256: sha_new,
                                                status: "pending" })
        deps[:repo].upsert_notice("fp-new-2", { title: "Added Event", start_date: "2026-10-21", all_day: true,
                                                year_groups: ["Year 3"], newsletter_sha256: sha_new,
                                                status: "approved" })
        deps[:repo].upsert_notice("fp-merged", { title: "Merged Event", start_date: "2026-10-22", all_day: true,
                                                 year_groups: ["Year 3"], newsletter_sha256: sha_dup,
                                                 status: "merged" })
        deps[:repo].upsert_routine("rfp-new", { title: "Library Day", days_of_week: ["WE"], year_groups: ["Year 3"],
                                                newsletter_sha256: sha_new })
      end

      before do
        seed_newsletters_table
        get "/newsletters"
      end

      it "orders newsletters by heading date and labels issues by their headings" do
        expect(last_response.status).to eq(200)
        body = last_response.body
        expect(body.index("Failed Title")).to be < body.index("Newsletter 14th October")
        expect(body.index("Newsletter 14th October"))
          .to be < body.index("Newsletter 12th October")
        expect(body.index("Newsletter 12th October")).to be < body.index("Legacy Title")
        expect(body).not_to include("Mon 19 Oct 2026 · Term 4 · Week 2")
        expect(body).not_to include("Newest Title")
        expect(body).not_to include("Duplicate Title")
        # BL-030: visible headings are stripped; the term/week survives sr-only.
        expect(body.scan('<span class="sr-only">, Term 4 Week 1</span>').size).to eq(2)
      end

      it "renders the riso card markup without table headers or Source/Result columns (BL-030)" do
        body = last_response.body
        expect(body).not_to include("<th>Source</th>")
        expect(body).not_to include("<th>Issue</th>")
        expect(body).not_to include("<th>Found</th>")
        expect(body).not_to include("<th>Result</th>")
        expect(body).not_to include("<th>Action</th>")
        expect(body).not_to include(%(class="table-wrap"))
        expect(body).not_to include(%(class="table newsletters-table"))
        expect(body).to include(%(class="nl-stack"))
        expect(body).to include(%(id="nl-#{sha_new}" class="nl-card nl-card-marigold" data-has-items="true"))
      end

      it "shows the failed-only status and Found breakdown with the duplicate-week chip" do
        body = last_response.body
        expect(body).not_to include(">Ready<")
        expect(body).to include("badge badge-action")
        expect(body).to include("timeout")
        expect(body).to include(">2 events</strong>")
        expect(body).not_to include("found-link")
        expect(body).to match(%r{/events\?tab=\w+#notice-fp-new-1})
        expect(body).to include("/routines?tab=")
        expect(body).to include(%(<span class="found-segment">all past</span>))
        expect(body).to include(%(<span class="found-segment">to review</span>))
        expect(body.scan("Nothing found").size).to eq(2)
        expect(body.scan("Duplicate week").size).to eq(1)
      end

      it "renders an expandable dropdown with ascending Events and Routines sub-sections for linked newsletters only" do
        body = last_response.body

        expect(body).to include(%(id="nl-#{sha_new}" class="nl-card nl-card-marigold" data-has-items="true"))
        expect(body).to include(%(data-newsletter-toggle="nl-items-#{sha_new}"))
        expect(body).to include(%(aria-controls="nl-items-#{sha_new}"))
        expect(body).to include(%(<button type="button" class="nl-expand-pill"))
        expect(body).to include(%(<div id="nl-items-#{sha_new}" class="nl-tray" hidden>))
        expect(body).to include("Events (2)")
        expect(body).to include("Routines (1)")
        expect(body.index("New Event")).to be < body.index("Added Event")
        expect(body).to include("Past · Added")
        expect(body).to include("Library Day")
        expect(body.scan("data-newsletter-toggle").size).to eq(1)
      end

      it "deep-links future items to their exact tab and other-year items with &all=1" do
        sha_future = "9" * 64
        deps[:repo].save_children([{ name: "Mia", year_group: "Year 3" }])
        deps[:repo].save_newsletter(sha_future, { source_url: "https://school.example.edu.au/enews?nid=99",
                                                  status: "ok", newsletter_title: "Future Title",
                                                  newsletter_heading_date: "2099-09-23",
                                                  newsletter_date: "2099-09-23",
                                                  parsed_at: Time.utc(2099, 9, 23, 1) })
        deps[:repo].upsert_notice("fp-future", { title: "Future Event", start_date: "2099-09-26", all_day: true,
                                                 year_groups: ["Year 3"], newsletter_sha256: sha_future,
                                                 status: "pending" })
        deps[:repo].upsert_notice("fp-other-year", { title: "Other Year Event", start_date: "2099-09-27",
                                                     all_day: true, year_groups: ["Year 6"],
                                                     newsletter_sha256: sha_future, status: "pending" })
        deps[:repo].upsert_routine("rfp-future", { title: "Future Routine", days_of_week: ["WE"],
                                                   start_date: "2099-09-24", year_groups: ["Year 3"],
                                                   newsletter_sha256: sha_future })

        get "/newsletters"
        body = last_response.body

        expect(body).to include("/events?tab=pending#notice-fp-future")
        expect(body).to include("/events?tab=pending&amp;all=1#notice-fp-other-year")
        expect(body).to include("/routines?tab=pending#routine-rfp-future")
        expect(body).to include("Other years")
        expect(body).to include("nl-item is-not-counted")
        # BL-030: pill counts grouped tray rows (3 incl. the other-year row)
        # while Found stays primary-only (1 event + 1 routine = 2).
        future_card = body[/<article id="nl-#{sha_future}".*?(?=<article id=|\z)/m]
        expect(future_card).to include(%(data-item-count="3"))
        expect(future_card).to include(%(<span class="nl-expand-label">3 items</span>))
        expect(future_card).to include(">1 event</strong>")
        expect(future_card).to include(">1 routine</strong>")
      end

      it "renders Source links, scanned dates, and row buttons" do
        body = last_response.body
        expect(body.scan(">Source</a>").size).to eq(4)
        expect(body).to include(%(href="#{url_new}" title="#{url_new}"))
        expect(body.scan(">nid=").size).to eq(0)
        expect(body).not_to include(">school.example.edu.au</a>")
        expect(body).to include(%(title="12 Oct, 12:00pm"))
        expect(body).to include(">12 Oct</span>")
        expect(body).to include("<h2>Newsletters</h2>")
        expect(body).to include(%(class="btn btn-ghost btn-sm">Try Again</button>))
        expect(body).to include(%(class="btn btn-ghost btn-sm">Rescan</button>))
      end
    end

    it "shows the illustration and message when no newsletters have been added yet (BL-028)" do
      get "/newsletters"

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("empty-illustration")
      expect(last_response.body).to include("No newsletters added yet.")
    end

    it "renders found counts alongside the failed badge for a failed row with linked yield (#76)" do
      sha_failed = "9" * 64
      deps[:repo].save_newsletter(sha_failed, { source_url: "https://school.example.edu.au/enews?nid=9",
                                                status: "failed", newsletter_title: "Failed But Found",
                                                error_reason: "timeout", newsletter_date: "2026-10-19" })
      deps[:repo].upsert_notice("fp-failed-1", { title: "Kept Event", start_date: "2026-10-20", all_day: true,
                                                 year_groups: ["Year 3"], newsletter_sha256: sha_failed,
                                                 status: "pending" })
      deps[:repo].upsert_routine("rfp-failed-1", { title: "Kept Routine", days_of_week: ["WE"],
                                                   year_groups: ["Year 3"], newsletter_sha256: sha_failed })

      get "/newsletters"
      expect(last_response.status).to eq(200)
      body = last_response.body
      expect(body).to include("Couldn&#39;t read")
      expect(body).to include(">1 event</strong>")
      expect(body).to include(%(<span class="found-segment">past</span>))
      expect(body).to include(">1 routine</strong>")
      expect(body).not_to include("Nothing found")
    end

    it "says an issue that only repeats known events has no new items, not that nothing was found" do
      %w[7 8].each do |char|
        deps[:repo].save_newsletter(char * 64, { source_url: "https://school.example.edu.au/enews?nid=#{char}",
                                                 status: "ok", newsletter_title: "Issue #{char}" })
      end
      seed_notice("a" * 64, title: "Swimming Carnival", start_date: "2026-10-20",
                            newsletter_sha256: "7" * 64, newsletter_sha256s: ["7" * 64, "8" * 64])

      get "/newsletters"
      card = last_response.body[%r{<article id="nl-8.*?</article>}m]
      expect(card).to include("No new items", ">1 item<")
      expect(card).not_to include("Nothing found")
    end

    it "gates rescan forms on the validated source URL (#96)" do
      sha_blank = "8" * 64
      sha_http = "7" * 64
      deps[:repo].save_newsletter(sha_blank, { source_url: "", status: "ok", newsletter_title: "Blank URL Row" })
      deps[:repo].save_newsletter(sha_http, { source_url: "http://school.example.edu.au/enews", status: "failed",
                                              newsletter_title: "Http URL Row", error_reason: "timeout" })

      get "/newsletters"
      expect(last_response.status).to eq(200)
      expect(last_response.body).not_to include(%(action="/newsletters/#{sha_blank}/rescan"))
      expect(last_response.body).not_to include(%(action="/newsletters/#{sha_http}/retry"))
      expect(last_response.body).not_to include(">Rescan</button>")
      expect(last_response.body).not_to include(">Try Again</button>")
    end

    it "renders undated newsletters last without raising" do
      sha_dated = "e" * 64
      sha_undated = "f" * 64
      deps[:repo].save_newsletter(sha_dated, { status: "ok", newsletter_title: "Dated Row",
                                               newsletter_date: "2026-10-12" })
      deps[:repo].save_newsletter(sha_undated, { status: "ok", newsletter_title: "Undated Row" })

      get "/newsletters"

      expect(last_response.status).to eq(200)
      expect(last_response.body.index("Dated Row")).to be < last_response.body.index("Undated Row")
      expect(last_response.body).not_to include("Date TBC")
    end

    it "logs structured warnings with action context on known ingestion errors" do
      sha = "7" * 64
      url = "https://school.example.edu.au/enews?nid=7"
      deps[:repo].save_newsletter(sha, { source_url: url, status: "ok", newsletter_title: "Term 4" })

      expect(deps[:logger]).to receive(:warn).with(
        event: "newsletter_ingest_failed",
        action: "rescan",
        error_class: "SchoolBell::Ingestion::UrlFetchError",
        message: "Blocked IP"
      )
      expect_url_fetch_error(url, SchoolBell::Ingestion::UrlFetchError, "Blocked IP")
      post_with_csrf("/newsletters/#{sha}/rescan", csrf: csrf)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("Rescan failed: Blocked IP")
    end

    it "rescues unexpected StandardError during rescan with error logging and friendly 422" do
      sha = "8" * 64
      url = "https://school.example.edu.au/enews?nid=8"
      deps[:repo].save_newsletter(sha, { source_url: url, status: "ok", newsletter_title: "Term 4" })

      expect(deps[:logger]).to receive(:error).with(
        event: "newsletter_ingest_unexpected_error",
        action: "rescan",
        error_class: "RuntimeError",
        message: "boom"
      )
      expect_url_fetch_error(url, RuntimeError, "boom")
      post_with_csrf("/newsletters/#{sha}/rescan", csrf: csrf)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include(
        "Rescan failed: Something went wrong while scanning this newsletter. Please try again."
      )
    end
  end
end
