# frozen_string_literal: true

require "spec_helper"
require "tempfile"
require_relative "support/fake_deps"

RSpec.describe "SchoolBell /admin" do
  include Rack::Test::Methods
  include FakeDepsHelper

  let(:built) { build_test_deps }
  let(:deps) { built[0] }
  let(:mocks) { built[1] }
  let(:app) { SchoolBell::App.rack_app(deps) }
  let(:sample_html) { File.read(File.expand_path("fixtures/schoolzine_sample.html", __dir__)) }

  it "redirects unauthenticated visitors from /events to /auth/login" do
    get "/events"
    expect(last_response.status).to eq(302)
    expect(last_response.headers["location"]).to end_with("/auth/login")
  end

  context "when authenticated" do
    before do
      sign_in_via_callback(mocks[:oauth])
      allow(mocks[:url_fetcher]).to receive(:fetch_image).and_return(mime_type: "image/webp", data: "img".b)
    end

    def csrf_token_for_session
      get "/events"
      extract_csrf_token(last_response.body)
    end

    it "fetches an HTML eNewsletter, caches by cleaned-text SHA-256 on repeat fetch, and populates /events" do
      expect(mocks[:url_fetcher]).to receive(:fetch).twice
                                                    .with("https://school.example.edu.au/enews?nid=1")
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

      csrf = csrf_token_for_session
      post "/newsletters/fetch",
           { "url" => "https://school.example.edu.au/enews?nid=1" },
           { "HTTP_X_CSRF_TOKEN" => csrf }

      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/events")

      get "/events"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Book Week Parade")
      expect(last_response.body).to include("From newsletter")

      # Second fetch of same HTML hits cleaned-text SHA-256 cache (Gemini not called again)
      post "/newsletters/fetch",
           { "url" => "https://school.example.edu.au/enews?nid=1" },
           { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(302)
    end

    it "rejects non-HTML content and SSRF URL fetch cleanly with 422" do
      csrf = csrf_token_for_session

      expect(mocks[:url_fetcher]).to receive(:fetch).with("https://school.example.edu.au/bad")
                                                    .and_return("not valid html")
      post "/newsletters/fetch", { "url" => "https://school.example.edu.au/bad" }, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(422)

      expect(mocks[:url_fetcher]).to receive(:fetch).with("https://169.254.169.254/latest")
                                                    .and_raise(SchoolBell::Ingestion::UrlFetchError, "Blocked IP")
      post "/newsletters/fetch", { "url" => "https://169.254.169.254/latest" }, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("Blocked IP")
    end

    it "persists failed extraction and allows manual Retry Extraction on /newsletters" do
      csrf = csrf_token_for_session
      expect(mocks[:url_fetcher]).to receive(:fetch).twice
                                                    .with("https://school.example.edu.au/enews?nid=2")
                                                    .and_return(sample_html)
      expect(mocks[:gemini_client]).to receive(:extract)
        .and_raise(SchoolBell::Extraction::ExtractionError, "Gemini timeout")

      post "/newsletters/fetch", { "url" => "https://school.example.edu.au/enews?nid=2" }, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(422)

      get "/newsletters"
      expect(last_response.body).to include("Couldn&#39;t read")
      expect(last_response.body).to include("Try Again")

      sha256 = SchoolBell::Ingestion::HtmlExtractor.new.extract!(sample_html)[:sha256]
      expect(mocks[:gemini_client]).to receive(:extract).and_return(
        "newsletter_title" => "Recovered",
        "events" => []
      )
      post "/newsletters/#{sha256}/retry", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(302)
    end

    it "edits, approves, handles detached 404/recreate, skips, and handles InvalidGrantError" do
      deps[:repo].upsert_notice("fp-1", {
                                  title: "P&C Meeting", start_date: "2026-06-10", all_day: true,
                                  status: "pending", sync_status: "unsynced"
                                })
      csrf = csrf_token_for_session

      post "/notices/fp-1/edit",
           { "title" => "P&C AGM", "start_date" => "2026-06-10", "all_day" => "1", "status" => "approved" },
           { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("P&amp;C AGM")
      expect(deps[:repo].get_notice("fp-1")[:status]).to eq("pending")

      allow(mocks[:oauth]).to receive(:refresh_access_token).with(sub: "sub-parent-1")
                                                            .and_return(access_token: "ya29.fresh")
      expect(mocks[:sync_service]).to receive(:sync_event)
        .and_return(sync_status: "synced", cal_event_id: "gcal-1")

      post "/notices/fp-1/approve", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
      expect(last_response.status).to eq(200)
      expect(deps[:repo].get_notice("fp-1")[:cal_event_id]).to eq("gcal-1")

      # Simulate external deletion -> detached
      expect(mocks[:sync_service]).to receive(:sync_event)
        .and_return(sync_status: "detached", cal_event_id: "gcal-1")
      post "/notices/fp-1/approve", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
      expect(last_response.body).to include("Add back to Calendar")

      # Recreate with cal_event_id: nil
      expect(mocks[:sync_service]).to receive(:sync_event) do |payload|
        expect(payload[:cal_event_id]).to be_nil
        { sync_status: "synced", cal_event_id: "gcal-2" }
      end
      post "/notices/fp-1/recreate", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
      expect(deps[:repo].get_notice("fp-1")[:cal_event_id]).to eq("gcal-2")

      # InvalidGrantError -> 401 reconnect prompt
      allow(mocks[:oauth]).to receive(:refresh_access_token)
        .and_raise(SchoolBell::Auth::InvalidGrantError, "revoked")
      post "/notices/fp-1/approve", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
      expect(last_response.status).to eq(401)
      expect(last_response.body).to include("Reconnect Google Calendar")

      # Skip and restore
      post "/notices/fp-1/skip", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(302)
      expect(deps[:repo].get_notice("fp-1")[:status]).to eq("skipped")

      post "/notices/fp-1/restore", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
      expect(last_response.status).to eq(200)
      expect(deps[:repo].get_notice("fp-1")[:status]).to eq("pending")

      # Bulk skip remaining pending notices
      deps[:repo].upsert_notice("fp-2", {
                                  title: "Cross Country", start_date: "2026-06-15", all_day: true,
                                  status: "approved", sync_status: "synced"
                                })
      post "/notices/skip_remaining", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
      expect(last_response.status).to eq(200)
      expect(deps[:repo].get_notice("fp-1")[:status]).to eq("skipped")
      expect(deps[:repo].get_notice("fp-2")[:status]).to eq("approved")
    end

    it "renders /settings, redirects legacy /admin/* paths, and rejects missing CSRF tokens" do
      get "/settings"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Australia/Sydney")

      get "/admin/queue"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/events")

      post "/notices/fp-1/skip", {}
      expect(last_response.status).to eq(403)
    end

    it "handles 404s, non-HTMX redirects, and retry edge cases" do
      csrf = csrf_token_for_session

      post "/notices/does-not-exist/skip", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(404)

      post "/newsletters/missing-sha/retry", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(404)

      deps[:repo].save_newsletter("no-url-failed", { status: "failed", error_reason: "timeout" })
      post "/newsletters/no-url-failed/retry", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(422)

      deps[:repo].save_newsletter("url-failed", { source_url: "https://school.test/bad", status: "failed" })
      expect(mocks[:url_fetcher]).to receive(:fetch).with("https://school.test/bad")
                                                    .and_raise(SchoolBell::Ingestion::UrlFetchError, "Blocked")
      post "/newsletters/url-failed/retry", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(422)

      deps[:repo].upsert_notice("fp-non-htmx", {
                                  title: "Assembly", start_date: "2026-06-12", all_day: true,
                                  status: "pending", sync_status: "unsynced"
                                })
      post "/notices/fp-non-htmx/edit",
           { "title" => "School Assembly", "start_date" => "2026-06-12", "all_day" => "1" },
           { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(302)
    end
  end
end
