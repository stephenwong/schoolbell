# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../../lib/store/firestore_repo"

RSpec.describe SchoolBell::Store::FirestoreRepo do
  let(:store) { {} }
  let(:fake_client) { FakeFirestore::Client.new(store) }
  let(:repo) { described_class.new(client: fake_client, prefix: "staging_") }

  describe "collection prefixing" do
    it "uses FIRESTORE_PREFIX for all collections" do
      repo.save_newsletter("abc123", { newsletter_title: "Term 2 Week 1", char_count: 1200 })
      repo.upsert_notice("fp1", { title: "Cross Country", start_date: "2026-05-01" })
      repo.upsert_oauth_token(
        sub: "sub-1",
        email: "parent1@household.test",
        encrypted_refresh_token: { ciphertext: "ct" }
      )
      repo.touch_usage_counter("2026-05-01", gemini_calls: 1)
      repo.upsert_routine("rt1", { title: "Sport Uniform", days_of_week: ["FR"] })

      expect(store.keys).to contain_exactly(
        "staging_newsletters",
        "staging_notices",
        "staging_oauth_tokens",
        "staging_usage_counters",
        "staging_routines"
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
    end

    it "delegates merge_notice_into to notices.merge_into" do
      repo.upsert_notice("fp-t", { title: "Target", location: "Hall", year_groups: ["Kindy"] })
      repo.upsert_notice("fp-s", { title: "Source", start_time: "09:00", year_groups: ["Year 1"] })

      merged = repo.merge_notice_into("fp-s", "fp-t")
      expect(merged[:fingerprint]).to eq("fp-t")
      expect(merged[:start_time]).to eq("09:00")
      expect(merged[:year_groups]).to eq(["Kindy", "Year 1"])
      expect(repo.get_notice("fp-s")[:status]).to eq("skipped")
    end
  end
end
