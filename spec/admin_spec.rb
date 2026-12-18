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
  let(:sample_pdf) { File.binread(File.expand_path("../public/sample_newsletter.pdf", __dir__)) }

  it "redirects unauthenticated visitors from /admin/queue to /auth/login" do
    get "/admin/queue"
    expect(last_response.status).to eq(302)
    expect(last_response.headers["location"]).to end_with("/auth/login")
  end

  context "when authenticated" do
    before do
      sign_in_via_callback(mocks[:oauth])
    end

    def csrf_token_for_session
      get "/admin/queue"
      extract_csrf_token(last_response.body)
    end

    it "uploads a PDF, caches by SHA-256 on repeat upload, and populates /admin/queue" do
      expect(mocks[:gemini_client]).to receive(:extract).once.and_return(
        "newsletter_title" => "Term 3 Week 1",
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
            "page_number" => 1
          }
        ]
      )

      csrf = csrf_token_for_session
      Tempfile.create(["nl", ".pdf"]) do |tf|
        tf.binmode
        tf.write(sample_pdf)
        tf.rewind
        post "/admin/sources/upload",
             { "pdf" => Rack::Test::UploadedFile.new(tf.path, "application/pdf") },
             { "HTTP_X_CSRF_TOKEN" => csrf }
      end

      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/admin/queue")

      get "/admin/queue"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Book Week Parade")

      # Second upload of same PDF hits SHA-256 cache (Gemini not called again)
      Tempfile.create(["nl2", ".pdf"]) do |tf|
        tf.binmode
        tf.write(sample_pdf)
        tf.rewind
        post "/admin/sources/upload",
             { "pdf" => Rack::Test::UploadedFile.new(tf.path, "application/pdf") },
             { "HTTP_X_CSRF_TOKEN" => csrf }
      end
      expect(last_response.status).to eq(302)
    end

    it "rejects invalid PDF upload and SSRF URL fetch cleanly with 422" do
      csrf = csrf_token_for_session

      Tempfile.create(["bad", ".pdf"]) do |tf|
        tf.write("not a pdf")
        tf.rewind
        post "/admin/sources/upload",
             { "pdf" => Rack::Test::UploadedFile.new(tf.path, "application/pdf") },
             { "HTTP_X_CSRF_TOKEN" => csrf }
      end
      expect(last_response.status).to eq(422)

      expect(mocks[:url_fetcher]).to receive(:fetch).with("https://169.254.169.254/latest")
                                                    .and_raise(SchoolBell::Ingestion::UrlFetchError, "Blocked IP")
      post "/admin/sources/fetch", { "url" => "https://169.254.169.254/latest" }, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("Blocked IP")
    end

    it "persists failed extraction and allows manual Retry Extraction on /admin/sources" do
      csrf = csrf_token_for_session
      expect(mocks[:url_fetcher]).to receive(:fetch).twice.with("https://school.test/n.pdf").and_return(sample_pdf)
      expect(mocks[:gemini_client]).to receive(:extract)
        .and_raise(SchoolBell::Extraction::ExtractionError, "Gemini timeout")

      post "/admin/sources/fetch", { "url" => "https://school.test/n.pdf" }, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(422)

      get "/admin/sources"
      expect(last_response.body).to include("failed")
      expect(last_response.body).to include("Retry Extraction")

      sha256 = Digest::SHA256.hexdigest(sample_pdf)
      expect(mocks[:gemini_client]).to receive(:extract).and_return(
        "newsletter_title" => "Recovered",
        "events" => []
      )
      post "/admin/newsletters/#{sha256}/retry", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(302)
    end

    it "edits, approves, handles detached 404/recreate, skips, and handles InvalidGrantError" do
      deps[:repo].upsert_notice("fp-1", {
                                  title: "P&C Meeting", start_date: "2026-06-10", all_day: true,
                                  status: "pending", sync_status: "unsynced"
                                })
      csrf = csrf_token_for_session

      post "/admin/notices/fp-1/edit",
           { "title" => "P&C AGM", "start_date" => "2026-06-10", "all_day" => "1", "status" => "approved" },
           { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("P&amp;C AGM")
      expect(deps[:repo].get_notice("fp-1")[:status]).to eq("pending")

      allow(mocks[:oauth]).to receive(:refresh_access_token).with(sub: "sub-parent-1")
                                                            .and_return(access_token: "ya29.fresh")
      expect(mocks[:sync_service]).to receive(:sync_event)
        .and_return(sync_status: "synced", cal_event_id: "gcal-1")

      post "/admin/notices/fp-1/approve", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
      expect(last_response.status).to eq(200)
      expect(deps[:repo].get_notice("fp-1")[:cal_event_id]).to eq("gcal-1")

      # Simulate external deletion -> detached
      expect(mocks[:sync_service]).to receive(:sync_event)
        .and_return(sync_status: "detached", cal_event_id: "gcal-1")
      post "/admin/notices/fp-1/approve", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
      expect(last_response.body).to include("Recreate Calendar Event")

      # Recreate with cal_event_id: nil
      expect(mocks[:sync_service]).to receive(:sync_event) do |payload|
        expect(payload[:cal_event_id]).to be_nil
        { sync_status: "synced", cal_event_id: "gcal-2" }
      end
      post "/admin/notices/fp-1/recreate", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
      expect(deps[:repo].get_notice("fp-1")[:cal_event_id]).to eq("gcal-2")

      # InvalidGrantError -> 401 reconnect prompt
      allow(mocks[:oauth]).to receive(:refresh_access_token)
        .and_raise(SchoolBell::Auth::InvalidGrantError, "revoked")
      post "/admin/notices/fp-1/approve", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
      expect(last_response.status).to eq(401)
      expect(last_response.body).to include("Reconnect Google Calendar")

      # Skip
      post "/admin/notices/fp-1/skip", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(302)
      expect(deps[:repo].get_notice("fp-1")[:status]).to eq("skipped")
    end

    it "renders /admin/settings and rejects missing CSRF tokens" do
      get "/admin/settings"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Australia/Sydney")

      post "/admin/notices/fp-1/skip", {}
      expect(last_response.status).to eq(403)
    end

    it "handles 404s, missing upload, oversized upload, non-HTMX redirects, and retry edge cases" do
      csrf = csrf_token_for_session

      post "/admin/notices/does-not-exist/skip", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(404)

      post "/admin/sources/upload", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(400)

      Tempfile.create(["huge", ".pdf"]) do |tf|
        tf.binmode
        tf.write("%PDF-1.4\n#{"A" * ((10 * 1024 * 1024) + 10)}")
        tf.rewind
        post "/admin/sources/upload",
             { "pdf" => Rack::Test::UploadedFile.new(tf.path, "application/pdf") },
             { "HTTP_X_CSRF_TOKEN" => csrf }
      end
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("10 MiB")

      post "/admin/newsletters/missing-sha/retry", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(404)

      deps[:repo].save_newsletter("upload-failed", { status: "failed", error_reason: "timeout" })
      post "/admin/newsletters/upload-failed/retry", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(422)

      deps[:repo].save_newsletter("url-failed", { source_url: "https://school.test/bad.pdf", status: "failed" })
      expect(mocks[:url_fetcher]).to receive(:fetch).with("https://school.test/bad.pdf")
                                                    .and_raise(SchoolBell::Ingestion::UrlFetchError, "Blocked")
      post "/admin/newsletters/url-failed/retry", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(422)

      deps[:repo].upsert_notice("fp-non-htmx", {
                                  title: "Assembly", start_date: "2026-06-12", all_day: true,
                                  status: "pending", sync_status: "unsynced"
                                })
      post "/admin/notices/fp-non-htmx/edit",
           { "title" => "School Assembly", "start_date" => "2026-06-12", "all_day" => "1" },
           { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(302)
    end
  end
end
