# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore_context"
require_relative "../../lib/store/firestore_repo"

RSpec.describe SchoolBell::Store::FirestoreRepo do
  include_context "fake firestore"
  let(:repo) { described_class.new(client: fake_client, prefix: "custom_") }

  describe "collection prefixing" do
    it "uses FIRESTORE_PREFIX for all collections" do
      repo.save_newsletter("abc123", { newsletter_title: "Term 2 Week 1", char_count: 1200 })
      repo.upsert_notice("fp1", { title: "Cross Country", start_date: "2026-05-01" })
      repo.upsert_oauth_token(
        sub: "sub-1",
        email: "parent1@household.test",
        encrypted_refresh_token: { ciphertext: "ct" }
      )
      repo.usage_counters.increment_bounded!("2026-05-01", max_calls: 5, now: Time.now.utc)
      repo.rate_limits.increment("rack::attack:test", 1, expires_in: 60)
      repo.upsert_routine("rt1", { title: "Sport Uniform", days_of_week: ["FR"] })
      repo.save_default_year_groups(["Year 3"])
      repo.revoke_sessions!("sub-1")

      expect(store.keys).to contain_exactly(
        "custom_newsletters",
        "custom_notices",
        "custom_oauth_tokens",
        "custom_usage_counters",
        "custom_rate_limits",
        "custom_routines",
        "custom_settings",
        "custom_session_revocations"
      )
    end
  end

  describe "delegation" do
    it "exposes sub-store instances" do
      expect(repo.newsletters).to be_a(SchoolBell::Store::NewsletterStore)
      expect(repo.notices).to be_a(SchoolBell::Store::NoticeStore)
      expect(repo.routines).to be_a(SchoolBell::Store::RoutineStore)
      expect(repo.oauth_tokens).to be_a(SchoolBell::Store::OAuthTokenCollection)
      expect(repo.usage_counters).to be_a(SchoolBell::Store::UsageCounterStore)
      expect(repo.rate_limits).to be_a(SchoolBell::Store::RateLimitStore)
      expect(repo.settings).to be_a(SchoolBell::Store::SettingsStore)
      expect(repo.session_revocations).to be_a(SchoolBell::Store::SessionRevocationStore)
    end

    it "delegates merge_notices_batch, delete_notice, and delete_skipped_notices" do
      repo.upsert_notice("fp-t", title: "T", start_date: "2026-12-01")
      repo.upsert_notice("fp-s", title: "S", start_date: "2026-12-01", location: "Hall")
      merged = repo.merge_notices_batch(["fp-s"], "fp-t", field_overrides: { title: "Merged T" })
      expect(merged[:title]).to eq("Merged T")

      repo.upsert_notice("fp-d1", title: "D1", status: "skipped")
      repo.upsert_notice("fp-d2", title: "D2", status: "skipped")
      expect(repo.delete_notice("fp-d1")).to be(true)
      expect(repo.delete_skipped_notices).to eq(1)
    end

    it "delegates merge_notice_into to notices.merge_into" do
      repo.upsert_notice("fp-t", { title: "Target", location: "Hall", year_groups: ["Kindy"] })
      repo.upsert_notice("fp-s", { title: "Source", start_time: "09:00", year_groups: ["Year 1"] })

      merged = repo.merge_notice_into("fp-s", "fp-t")
      expect(merged[:fingerprint]).to eq("fp-t")
      expect(merged[:start_time]).to eq("09:00")
      expect(merged[:year_groups]).to eq(["Kindy", "Year 1"])
      expect(repo.get_notice("fp-s")[:status]).to eq("merged")
    end
  end

  describe "default client wiring" do
    it "passes the logger through to the default REST client" do
      logger = Object.new
      built = described_class.build_default_client("test-project", logger: logger)

      expect(built).to be_a(SchoolBell::Store::FirestoreRestClient)
      expect(built.instance_variable_get(:@logger)).to equal(logger)
    end
  end
end
