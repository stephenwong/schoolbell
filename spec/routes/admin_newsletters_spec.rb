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

  context "when authenticated" do
    before do
      sign_in_via_callback(mocks[:oauth])
      allow(mocks[:url_fetcher]).to receive(:fetch_image).and_return(mime_type: "image/webp", data: "img".b)
    end

    it "fetches an HTML eNewsletter, caches by cleaned-text SHA-256 on repeat fetch, and populates /events" do
      url = "https://school.example.edu.au/enews?nid=1"
      expect(mocks[:url_fetcher]).to receive(:fetch).twice
                                                    .with(url, deadline: kind_of(Numeric))
                                                    .and_return(sample_html)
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

    it "rejects non-HTML content and SSRF URL fetch cleanly with 422" do
      expect(mocks[:url_fetcher]).to receive(:fetch).with("https://school.example.edu.au/bad",
                                                          deadline: kind_of(Numeric))
                                                    .and_return("not valid html")
      post_with_csrf("/newsletters/fetch", { "url" => "https://school.example.edu.au/bad" }, csrf: csrf)
      expect(last_response.status).to eq(422)

      expect(mocks[:url_fetcher]).to receive(:fetch).with("https://169.254.169.254/latest", deadline: kind_of(Numeric))
                                                    .and_raise(SchoolBell::Ingestion::UrlFetchError, "Blocked IP")
      post_with_csrf("/newsletters/fetch", { "url" => "https://169.254.169.254/latest" }, csrf: csrf)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("Blocked IP")
    end

    it "persists failed extraction and allows manual Retry Extraction on /newsletters" do
      url = "https://school.example.edu.au/enews?nid=2"
      expect(mocks[:url_fetcher]).to receive(:fetch).twice
                                                    .with(url, deadline: kind_of(Numeric))
                                                    .and_return(sample_html)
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
      expect(mocks[:url_fetcher]).to receive(:fetch).with("https://school.test/bad", deadline: kind_of(Numeric))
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

      expect(mocks[:url_fetcher]).to receive(:fetch).with(url, deadline: kind_of(Numeric)).and_return(sample_html)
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
      expect(mocks[:url_fetcher]).to receive(:fetch).with(url, deadline: kind_of(Numeric))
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
      expect(mocks[:url_fetcher]).to receive(:fetch).with(url, deadline: kind_of(Numeric)).and_raise(RuntimeError,
                                                                                                     "boom")
      post_with_csrf("/newsletters/#{sha}/rescan", csrf: csrf)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include(
        "Rescan failed: Something went wrong while scanning this newsletter. Please try again."
      )
    end
  end
end
