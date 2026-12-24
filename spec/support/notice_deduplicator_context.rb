# frozen_string_literal: true

require_relative "fake_firestore"
require_relative "deduper_decisions_helper"
require_relative "../../lib/security/log_redactor"

# Shared lets/helpers for the NoticeDeduplicator specs (#128 split).
# Uses the explicit class rather than described_class, which is not
# reliable inside a shared context.
RSpec.shared_context "notice deduplicator" do
  include DeduperDecisionsHelper

  let(:firestore) { FakeFirestore::Client.new({}) }
  let(:repo) { SchoolBell::Store::FirestoreRepo.new(client: firestore, prefix: "test_") }
  let(:logger) { instance_double(SchoolBell::Security::LogRedactor, info: nil, warn: nil) }
  let(:decisions_client) { instance_double(SchoolBell::Extraction::OpenRouterDecisionsClient) }

  def fp(char)
    char * 64
  end

  def build_deduper(**overrides)
    defaults = { repo: repo, decisions_client: decisions_client, logger: logger }
    SchoolBell::Dedup::NoticeDeduplicator.new(**defaults, **overrides)
  end

  def expected_counts(merged: 0, routine_overlaps: 0, flagged: 0, incomplete: 0)
    { merged: merged, routine_overlaps: routine_overlaps, flagged: flagged, incomplete: incomplete }
  end
end
