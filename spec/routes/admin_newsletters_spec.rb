# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

RSpec.describe "SchoolBell /newsletters" do
  include_context "rack app with fake deps"

  let(:csrf) { csrf_token_for("/events") }

  let(:sample_html) { File.read(File.expand_path("../fixtures/schoolzine_sample.html", __dir__)) }

  it "keeps ingestion error rescue list ordered and complete" do
    expected = [
      SchoolBell::Ingestion::UrlFetchError,
      SchoolBell::Ingestion::HtmlExtractionError,
      SchoolBell::QuotaErrors::QuotaError,
      SchoolBell::Extraction::ExtractionError,
      SchoolBell::Extraction::SanitizationError
    ]
    expect(SchoolBell::Ingestion::Pipeline::PERSIST_FAILURE_ERRORS).to eq(expected[2..])
    expect(SchoolBell::AdminNewslettersHandlers::INGESTION_ERRORS).to eq(expected)
  end

  it "pins the newsletters table CSS rules that markup alone cannot prove" do
    css = File.read(File.expand_path("../../public/css/components.css", __dir__))

    expect(css).to include(<<~CSS.strip)
      .table {
        width: 100%;
        min-width: 560px;
        border-collapse: separate;
        border-spacing: 0;
    CSS
    expect(css).to include(<<~CSS.strip)
      .table-wrap {
        overflow-x: auto;
      }
    CSS
    expect(css).to include(<<~CSS.strip)
      .table th:first-child {
        border-top-left-radius: var(--radius-sm);
      }
    CSS
    expect(css).to include(<<~CSS.strip)
      .table th:last-child {
        border-top-right-radius: var(--radius-sm);
      }
    CSS
    expect(css).to include(<<~CSS.strip)
      .newsletters-table {
        table-layout: fixed;
      }
    CSS
    expect(css).to include(".newsletters-table th:nth-child(1) {\n  width: 34%;\n}")
    expect(css).to include(".newsletters-table th:nth-child(2) {\n  width: 32%;\n}")
    expect(css).to include(".newsletters-table th:nth-child(3) {\n  width: 16%;\n}")
    expect(css).to include(".newsletters-table th:nth-child(4) {\n  width: 18%;\n}")
    expect(css).to include(".sr-only {")
  end

  it "pins the ?tab= allowlist and set-before-apply order scoped to initFilters in filters.js" do
    js = File.read(File.expand_path("../../public/js/filters.js", __dir__))
    init_body = js[/function initFilters\(\) \{.*?\n  \}/m].to_s

    expect(init_body).not_to be_empty
    expect(init_body).to include('["upcoming", "pending", "approved", "skipped", "past"]')
    expect(init_body.index("URLSearchParams")).to be < init_body.index("setStatusFilter(tabParam)")
    expect(init_body.index("setStatusFilter(tabParam)")).to be < init_body.index("applyFilters()")
  end

  context "when authenticated" do
    before do
      sign_in_via_callback(mocks[:oauth])
      allow(mocks[:url_fetcher]).to receive(:fetch_image).and_return(mime_type: "image/webp", data: "img".b)
    end

    it "fetches an HTML eNewsletter, caches by cleaned-text SHA-256 on repeat fetch, and populates /events" do
      url = "https://school.example.edu.au/enews?nid=1"
      fetcher = mocks[:url_fetcher]
      expect(fetcher).to receive(:fetch_with_final_url)
        .twice
        .with(url, deadline: kind_of(Numeric))
        .and_return(data: sample_html, final_url: url)
      expect(mocks[:gemini_client]).to receive(:extract).once.and_return(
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
      fetcher = mocks[:url_fetcher]
      expect(fetcher).to receive(:fetch_with_final_url)
        .with(original_url, deadline: kind_of(Numeric))
        .and_return(data: sample_html, final_url: final_url)
      expect(mocks[:gemini_client]).to receive(:extract).and_return(
        "newsletter_title" => "Term 4 Week 9", "events" => []
      )

      post_with_csrf("/newsletters/fetch", { "url" => original_url }, csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(fetched_images).to include("https://school.example.edu.au/_rimage/media/2/800x0/webp/term4-dates-flyer.webp")

      saved = deps[:repo].list_newsletters.first
      expect(saved[:source_url]).to eq(original_url)
    end

    it "rejects non-HTML content and SSRF URL fetch cleanly with 422" do
      fetcher = mocks[:url_fetcher]
      expect(fetcher).to receive(:fetch_with_final_url)
        .with("https://school.example.edu.au/bad", deadline: kind_of(Numeric))
        .and_return(data: "not valid html", final_url: "https://school.example.edu.au/bad")
      post_with_csrf("/newsletters/fetch", { "url" => "https://school.example.edu.au/bad" }, csrf: csrf)
      expect(last_response.status).to eq(422)

      expect(fetcher).to receive(:fetch_with_final_url)
        .with("https://169.254.169.254/latest", deadline: kind_of(Numeric))
        .and_raise(SchoolBell::Ingestion::UrlFetchError, "Blocked IP")
      post_with_csrf("/newsletters/fetch", { "url" => "https://169.254.169.254/latest" }, csrf: csrf)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("Blocked IP")
    end

    it "persists failed extraction and allows manual Retry Extraction on /newsletters" do
      url = "https://school.example.edu.au/enews?nid=2"
      fetcher = mocks[:url_fetcher]
      expect(fetcher).to receive(:fetch_with_final_url)
        .twice
        .with(url, deadline: kind_of(Numeric))
        .and_return(data: sample_html, final_url: url)
      expect(mocks[:gemini_client]).to receive(:extract)
        .and_raise(SchoolBell::Extraction::ExtractionError, "Gemini timeout")

      post_with_csrf("/newsletters/fetch", { "url" => "https://school.example.edu.au/enews?nid=2" }, csrf: csrf)
      expect(last_response.status).to eq(422)

      get "/newsletters"
      expect(last_response.body).to include("Couldn&#39;t read")
      expect(last_response.body).to include("Try Again")

      sha256 = SchoolBell::Ingestion::HtmlExtractor.new.extract!(sample_html)[:sha256]
      expect(mocks[:gemini_client]).to receive(:extract).and_return(
        "newsletter_title" => "Recovered",
        "events" => []
      )
      post_with_csrf("/newsletters/#{sha256}/retry", csrf: csrf)
      expect(last_response.status).to eq(302)
    end

    it "returns 404 when retrying an unknown newsletter" do
      post_with_csrf("/newsletters/missing-sha/retry", csrf: csrf)
      expect(last_response.status).to eq(404)
    end

    it "returns 404 when retrying a valid-format but missing newsletter" do
      post_with_csrf("/newsletters/#{"e" * 64}/retry", csrf: csrf)
      expect(last_response.status).to eq(404)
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
      fetcher = mocks[:url_fetcher]
      expect(fetcher).to receive(:fetch_with_final_url)
        .with("https://school.test/bad", deadline: kind_of(Numeric))
        .and_raise(SchoolBell::Ingestion::UrlFetchError, "Blocked")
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

      fetcher = mocks[:url_fetcher]
      expect(fetcher).to receive(:fetch_with_final_url)
        .with(url, deadline: kind_of(Numeric))
        .and_return(data: sample_html, final_url: url)
      expect(mocks[:gemini_client]).to receive(:extract).and_return(
        "newsletter_title" => "Term 4 Week 10",
        "events" => []
      )

      post_with_csrf("/newsletters/#{sha}/rescan", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/events")
    end

    it "returns 404 when rescanning an invalid or missing newsletter" do
      post_with_csrf("/newsletters/not-a-sha/rescan", csrf: csrf)
      expect(last_response.status).to eq(404)

      post_with_csrf("/newsletters/#{"d" * 64}/rescan", csrf: csrf)
      expect(last_response.status).to eq(404)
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

    it "renders heading issue labels, Option A Found breakdown, duplicate chip, Source links, and failed-only status" do
      url_new = "https://school.example.edu.au/enews?nid=10"
      sha_new = "a" * 64
      sha_dup = "b" * 64
      sha_failed = "c" * 64
      sha_legacy = "d" * 64
      deps[:repo].save_newsletter(sha_new, { source_url: url_new, status: "ok", newsletter_title: "Newest Title",
                                             newsletter_heading: "Newsletter 12th October, Term 4 Week 1",
                                             newsletter_heading_date: "2026-10-12",
                                             newsletter_date: "2026-10-12", parsed_at: Time.utc(2026, 10, 12, 1) })
      deps[:repo].save_newsletter(sha_dup, { source_url: url_new, status: "ok", newsletter_title: "Duplicate Title",
                                             newsletter_heading: "Newsletter 14th October, Term 4 Week 1",
                                             newsletter_heading_date: "2026-10-14",
                                             newsletter_date: "2026-10-14", parsed_at: Time.utc(2026, 10, 14, 1) })
      deps[:repo].save_newsletter(sha_failed, { source_url: url_new, status: "failed", newsletter_title: "Failed Title",
                                                newsletter_date: "2026-10-19", error_reason: "timeout",
                                                parsed_at: Time.utc(2026, 10, 19, 1) })
      deps[:repo].save_newsletter(sha_legacy, { source_url: "https://school.example.edu.au/enews", status: "ok",
                                                newsletter_title: "Legacy Title",
                                                parsed_at: Time.utc(2026, 10, 5, 12, 0) })
      deps[:repo].upsert_notice("fp-new-1", { title: "New Event", start_date: "2026-10-20", all_day: true,
                                              year_groups: ["Year 3"], newsletter_sha256: sha_new, status: "pending" })
      deps[:repo].upsert_notice("fp-new-2", { title: "Added Event", start_date: "2026-10-21", all_day: true,
                                              year_groups: ["Year 3"], newsletter_sha256: sha_new, status: "approved" })
      deps[:repo].upsert_notice("fp-merged", { title: "Merged Event", start_date: "2026-10-22", all_day: true,
                                               year_groups: ["Year 3"], newsletter_sha256: sha_dup, status: "merged" })
      deps[:repo].upsert_routine("rfp-new", { title: "Library Day", days_of_week: ["WE"], year_groups: ["Year 3"],
                                              newsletter_sha256: sha_new })

      get "/newsletters"

      expect(last_response.status).to eq(200)
      body = last_response.body
      expect(body.index("Failed Title")).to be < body.index("Newsletter 14th October, Term 4 Week 1")
      expect(body.index("Newsletter 14th October, Term 4 Week 1"))
        .to be < body.index("Newsletter 12th October, Term 4 Week 1")
      expect(body.index("Newsletter 12th October, Term 4 Week 1")).to be < body.index("Legacy Title")
      expect(body).not_to include("Mon 19 Oct 2026 · Term 4 · Week 2")
      expect(body).not_to include("Newest Title")
      expect(body).not_to include("Duplicate Title")
      expect(body).not_to include("<th>Source</th>")
      expect(body).to include("<th>Issue</th>")
      expect(body).to include("<th>Found</th>")
      expect(body).not_to include("<th>Result</th>")
      expect(body).to include('<span class="sr-only">Action</span>')
      expect(body).to include(%(class="table-wrap"))
      expect(body).to include(%(class="table newsletters-table"))
      expect(body).not_to include(">Ready<")
      expect(body).to include("badge badge-danger")
      expect(body).to include("timeout")
      expect(body).to include(">2 events</strong>")
      expect(body).to include(%(href="/events?tab=pending">1 to review</a>))
      expect(body).to include(%(href="/events?tab=approved">1 added</a>))
      expect(body).to include(%(href="/routines">to review</a>))
      expect(body.scan("Nothing found").size).to eq(2)
      expect(body.scan("Duplicate week").size).to eq(1)
      expect(body.scan(">Source</a>").size).to eq(4)
      expect(body).to include(%(href="#{url_new}" title="#{url_new}"))
      expect(body.scan(">nid=").size).to eq(0)
      expect(body).not_to include(">school.example.edu.au</a>")
      expect(body).to include(%(title="12 Oct, 12:00pm"))
      expect(body).to include(">12 Oct</span>")
      expect(body).to include(%(class="btn btn-secondary btn-sm">Try Again</button>))
      expect(body).to include(%(class="btn btn-ghost btn-sm">Rescan</button>))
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
      expect(body).to include(%(href="/events?tab=pending">to review</a>))
      expect(body).to include(">1 routine</strong>")
      expect(body).not_to include("Nothing found")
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
      fetcher = mocks[:url_fetcher]
      expect(fetcher).to receive(:fetch_with_final_url)
        .with(url, deadline: kind_of(Numeric))
        .and_raise(SchoolBell::Ingestion::UrlFetchError, "Blocked IP")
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
      fetcher = mocks[:url_fetcher]
      expect(fetcher).to receive(:fetch_with_final_url)
        .with(url, deadline: kind_of(Numeric))
        .and_raise(RuntimeError, "boom")
      post_with_csrf("/newsletters/#{sha}/rescan", csrf: csrf)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include(
        "Rescan failed: Something went wrong while scanning this newsletter. Please try again."
      )
    end
  end
end
