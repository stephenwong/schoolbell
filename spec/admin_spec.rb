# frozen_string_literal: true

require "spec_helper"
require_relative "support/fake_deps"

RSpec.describe "SchoolBell /admin" do
  include_context "rack app with fake deps"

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

      csrf = csrf_token_for("/events")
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
      csrf = csrf_token_for("/events")

      expect(mocks[:url_fetcher]).to receive(:fetch).with("https://school.example.edu.au/bad")
                                                    .and_return("not valid html")
      post_with_csrf("/newsletters/fetch", { "url" => "https://school.example.edu.au/bad" }, csrf: csrf)
      expect(last_response.status).to eq(422)

      expect(mocks[:url_fetcher]).to receive(:fetch).with("https://169.254.169.254/latest")
                                                    .and_raise(SchoolBell::Ingestion::UrlFetchError, "Blocked IP")
      post_with_csrf("/newsletters/fetch", { "url" => "https://169.254.169.254/latest" }, csrf: csrf)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("Blocked IP")
    end

    it "persists failed extraction and allows manual Retry Extraction on /newsletters" do
      csrf = csrf_token_for("/events")
      expect(mocks[:url_fetcher]).to receive(:fetch).twice
                                                    .with("https://school.example.edu.au/enews?nid=2")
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

    describe "notice actions" do
      def seed_notice(fingerprint = "fp-1", **overrides)
        defaults = {
          title: "P&C Meeting", start_date: "2026-06-10", all_day: true,
          status: "pending", sync_status: "unsynced"
        }
        deps[:repo].upsert_notice(fingerprint, defaults.merge(overrides))
      end

      it "edits mutable fields via HTMX without allowing status mass-assignment" do
        seed_notice
        csrf = csrf_token_for("/events")

        post_with_csrf(
          "/notices/fp-1/edit",
          { "title" => "P&C AGM", "start_date" => "2026-06-10", "all_day" => "1", "status" => "approved" },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("P&amp;C AGM")
        expect(deps[:repo].get_notice("fp-1")[:status]).to eq("pending")
      end

      it "redirects on non-HTMX notice edit" do
        seed_notice("fp-non-htmx", title: "Assembly", start_date: "2026-06-12")
        csrf = csrf_token_for("/events")

        post_with_csrf(
          "/notices/fp-non-htmx/edit",
          { "title" => "School Assembly", "start_date" => "2026-06-12", "all_day" => "1" },
          csrf: csrf
        )
        expect(last_response.status).to eq(302)
      end

      it "approves a notice and syncs it to Google Calendar" do
        seed_notice
        csrf = csrf_token_for("/events")
        allow(mocks[:oauth]).to receive(:refresh_access_token).with(sub: "sub-parent-1")
                                                              .and_return(access_token: "ya29.fresh")
        expect(mocks[:sync_service]).to receive(:sync_event)
          .and_return(sync_status: "synced", cal_event_id: "gcal-1")

        post_with_csrf("/notices/fp-1/approve", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(deps[:repo].get_notice("fp-1")[:cal_event_id]).to eq("gcal-1")
      end

      it "marks a notice detached when Google Calendar returns 404 on approve" do
        seed_notice(status: "approved", sync_status: "synced", cal_event_id: "gcal-1")
        csrf = csrf_token_for("/events")
        allow(mocks[:oauth]).to receive(:refresh_access_token).with(sub: "sub-parent-1")
                                                              .and_return(access_token: "ya29.fresh")
        expect(mocks[:sync_service]).to receive(:sync_event)
          .and_return(sync_status: "detached", cal_event_id: "gcal-1")

        post_with_csrf("/notices/fp-1/approve", csrf: csrf, htmx: true)
        expect(last_response.body).to include("Add back to Calendar")
      end

      it "recreates a detached notice with cal_event_id cleared" do
        seed_notice(status: "approved", sync_status: "detached", cal_event_id: "gcal-1")
        csrf = csrf_token_for("/events")
        allow(mocks[:oauth]).to receive(:refresh_access_token).with(sub: "sub-parent-1")
                                                              .and_return(access_token: "ya29.fresh")
        expect(mocks[:sync_service]).to receive(:sync_event) do |payload|
          expect(payload[:cal_event_id]).to be_nil
          { sync_status: "synced", cal_event_id: "gcal-2" }
        end

        post_with_csrf("/notices/fp-1/recreate", csrf: csrf, htmx: true)
        expect(deps[:repo].get_notice("fp-1")[:cal_event_id]).to eq("gcal-2")
      end

      it "returns 401 reconnect prompt when Google OAuth raises InvalidGrantError" do
        seed_notice
        csrf = csrf_token_for("/events")
        allow(mocks[:oauth]).to receive(:refresh_access_token)
          .and_raise(SchoolBell::Auth::InvalidGrantError, "revoked")

        post_with_csrf("/notices/fp-1/approve", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(401)
        expect(last_response.body).to include("Reconnect Google Calendar")
      end

      it "skips a notice via non-HTMX redirect and restores it via HTMX" do
        seed_notice
        csrf = csrf_token_for("/events")

        post_with_csrf("/notices/fp-1/skip", csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(deps[:repo].get_notice("fp-1")[:status]).to eq("skipped")

        post_with_csrf("/notices/fp-1/restore", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(deps[:repo].get_notice("fp-1")[:status]).to eq("pending")
      end

      it "bulk skips only remaining pending notices" do
        seed_notice("fp-1", status: "pending", sync_status: "unsynced")
        seed_notice("fp-2", title: "Cross Country", start_date: "2026-06-15",
                            status: "approved", sync_status: "synced")
        csrf = csrf_token_for("/events")

        post_with_csrf("/notices/skip_remaining", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(deps[:repo].get_notice("fp-1")[:status]).to eq("skipped")
        expect(deps[:repo].get_notice("fp-2")[:status]).to eq("approved")
      end
    end

    describe "settings, redirects, and error edge cases" do
      it "renders /settings with configured timezone" do
        get "/settings"
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Australia/Sydney")
      end

      it "redirects legacy /admin/* paths to /events" do
        get "/admin/queue"
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/events")
      end

      it "rejects POST requests missing a CSRF token with 403" do
        post "/notices/fp-1/skip", {}
        expect(last_response.status).to eq(403)
      end

      it "returns 404 when skipping an unknown notice" do
        csrf = csrf_token_for("/events")
        post_with_csrf("/notices/does-not-exist/skip", csrf: csrf)
        expect(last_response.status).to eq(404)
      end

      it "returns 404 when retrying an unknown newsletter" do
        csrf = csrf_token_for("/events")
        post_with_csrf("/newsletters/missing-sha/retry", csrf: csrf)
        expect(last_response.status).to eq(404)
      end

      it "returns 422 when retrying a failed newsletter without a source_url" do
        csrf = csrf_token_for("/events")
        deps[:repo].save_newsletter("no-url-failed", { status: "failed", error_reason: "timeout" })
        post_with_csrf("/newsletters/no-url-failed/retry", csrf: csrf)
        expect(last_response.status).to eq(422)
      end

      it "returns 422 when retrying a failed newsletter hits UrlFetchError" do
        csrf = csrf_token_for("/events")
        deps[:repo].save_newsletter("url-failed", { source_url: "https://school.test/bad", status: "failed" })
        expect(mocks[:url_fetcher]).to receive(:fetch).with("https://school.test/bad")
                                                      .and_raise(SchoolBell::Ingestion::UrlFetchError, "Blocked")
        post_with_csrf("/newsletters/url-failed/retry", csrf: csrf)
        expect(last_response.status).to eq(422)
      end
    end
  end
end
