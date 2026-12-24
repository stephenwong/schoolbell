# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore_context"
require_relative "../../lib/store/firestore_repo"

# The fake can't run two writers at once, so these check that each read and
# write which must not interleave with another runs in one transaction.
RSpec.describe SchoolBell::Store::FirestoreRepo, "transactions" do
  include_context "fake firestore"
  let(:repo) { described_class.new(client: fake_client, prefix: "custom_") }

  before do
    repo.upsert_notice("fp-1", title: "Fete")
    repo.upsert_notice("fp-skip", title: "Bogus", status: "skipped")
    repo.upsert_routine("rt-1", { title: "Sport Uniform", days_of_week: ["FR"] })
  end

  {
    "counting a request for the rate limiter" => ->(repo) { repo.rate_limits.increment("k", 1, expires_in: 60) },
    "signing out everywhere" => ->(repo) { repo.revoke_sessions!("sub-1") },
    "editing an event" => ->(repo) { repo.notices.update_fields("fp-1", title: "Gala") },
    "editing a routine" => ->(repo) { repo.routines.update_fields("rt-1", { title: "Library" }) },
    "skipping a duplicate" => ->(repo) { repo.notices.skip_if_pending_unlinked("fp-1") },
    "deleting an event" => ->(repo) { repo.notices.delete("fp-skip") }
  }.each do |name, action|
    it "uses one transaction when #{name}" do
      repo # build before counting
      expect(fake_client).to receive(:transaction).once.and_call_original

      action.call(repo)
    end
  end
end
