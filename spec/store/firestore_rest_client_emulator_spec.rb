# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/store/firestore_repo"
require_relative "../../lib/store/firestore_rest_client"

# BL-021 Phase 3b emulator coverage: exercises the store paths the plan
# enumerates (counters, merges, bulk, conditional, delete_skipped,
# settings, clearable fields) against a real Firestore emulator through
# the REST client. Skipped unless FIRESTORE_EMULATOR_HOST is set, e.g.:
#   gcloud beta emulators firestore start --host-port=127.0.0.1:8085
#   FIRESTORE_EMULATOR_HOST=127.0.0.1:8085 bundle exec rspec spec/store/firestore_rest_client_emulator_spec.rb
RSpec.describe "FirestoreRestClient against the emulator" do
  before(:all) do
    skip "FIRESTORE_EMULATOR_HOST not set" unless ENV["FIRESTORE_EMULATOR_HOST"].to_s.strip != ""
  end

  let(:prefix) { "emu_#{Process.pid}_" }
  let(:rest_client) do
    SchoolBell::Store::FirestoreRestClient.new(
      project_id: ENV.fetch("FIRESTORE_PROJECT_ID", "schoolbell-local"),
      emulator_host: ENV.fetch("FIRESTORE_EMULATOR_HOST", nil)
    )
  end
  let(:repo) { SchoolBell::Store::FirestoreRepo.new(client: rest_client, prefix: prefix) }

  def notice_attrs(overrides = {})
    { title: "Emulator Event", start_date: "2026-10-12", all_day: true,
      status: "pending", sync_status: "unsynced" }.merge(overrides)
  end

  it "increments the usage counter transactionally and enforces the bound" do
    expect(repo.usage_counters.increment_bounded!("2026-12-22", max_calls: 2, now: Time.utc(2026, 12, 22))).to eq(1)
    expect(repo.usage_counters.increment_bounded!("2026-12-22", max_calls: 2, now: Time.utc(2026, 12, 22))).to eq(2)
    expect do
      repo.usage_counters.increment_bounded!("2026-12-22", max_calls: 2, now: Time.utc(2026, 12, 22))
    end.to raise_error(SchoolBell::Store::UsageCounterStore::LimitExceededError)
  end

  it "upserts a notice preserving created_at and round-trips expires_at as a timestamp" do
    fp = "e" * 64
    first = repo.upsert_notice(fp, notice_attrs)
    # Re-upsert preserves the canonical title (MergePolicy) but applies
    # mutable enrichments such as location.
    second = repo.upsert_notice(fp, notice_attrs(title: "Renamed", location: "School Hall"))

    expect(second[:location]).to eq("School Hall")
    # Firestore timestamps carry microsecond precision on the wire (the
    # in-memory first upsert returns the untruncated Time.now.utc).
    expect(second[:created_at].to_i).to eq(first[:created_at].to_i)
    expect(second[:expires_at]).to be_a(Time)
  end

  it "keeps a later newsletter's details when an older one is saved afterwards" do
    fp = "d" * 64
    repo.upsert_notice(fp, notice_attrs(location: "Hall", issued_on: "2026-10-05"))
    repo.upsert_notice(fp, notice_attrs(location: "Library", issued_on: "2026-10-12"))

    expect(repo.upsert_notice(fp, notice_attrs(location: "Hall", issued_on: "2026-10-05"))[:location]).to eq("Library")
    older = "0" * 64
    repo.upsert_notice(older, notice_attrs(status: "merged", merged_into: fp))
    expect(repo.fill_notice_blanks(older, notice_attrs(location: "Oval", deadline: "2026-10-09")))
      .to include(location: "Library", deadline: "2026-10-09")
  end

  # The in-memory fake accepts any time, but Firestore refuses one after the year 9999.
  it "saves an event and a routine that end on 9999-12-31" do
    repo.upsert_notice("9" * 64, notice_attrs(end_date: "9999-12-31"))
    repo.upsert_routine("8" * 64, { title: "Library", days_of_week: ["TU"], end_date: "9999-12-31" })

    saved = [repo.get_notice("9" * 64), repo.get_routine("8" * 64)]
    expect(saved.map { |item| item[:expires_at].year }).to eq([9999, 9999])
  end

  it "clears newsletter error_reason with an explicit null (key present)" do
    sha = "f" * 64
    repo.save_newsletter(sha, status: "failed", error_reason: "boom", parsed_at: Time.utc(2026, 12, 1))
    repo.save_newsletter(sha, status: "ok", error_reason: nil, parsed_at: Time.utc(2026, 12, 1))

    raw = rest_client.col("#{prefix}newsletters").doc(sha).get
    expect(raw.data.key?(:error_reason)).to be(true)
    expect(raw.data[:error_reason]).to be_nil
    expect(repo.get_newsletter(sha)[:status]).to eq("ok")
  end

  it "applies conditional skip only while pending and unlinked" do
    fp = "1" * 64
    repo.upsert_notice(fp, notice_attrs)

    skipped = repo.skip_notice_if_pending_unlinked(fp)
    expect(skipped[:status]).to eq("skipped")
    expect(repo.skip_notice_if_pending_unlinked(fp)).to be_nil
  end

  it "bulk-updates sync status with an expected_status guard" do
    fp_a = "2" * 64
    fp_b = "3" * 64
    repo.upsert_notice(fp_a, notice_attrs(status: "approved"))
    repo.upsert_notice(fp_b, notice_attrs(status: "pending"))

    results = repo.bulk_update_notice_sync([fp_a, fp_b], status: "synced", expected_status: "approved")

    expect(results.map { |r| r[:status] }).to eq(%w[synced pending])
    expect(repo.get_notice(fp_a)[:status]).to eq("synced")
    expect(repo.get_notice(fp_b)[:status]).to eq("pending")
  end

  it "delete_skipped removes skipped unlinked notices but keeps calendar-linked ones" do
    fp_plain = "4" * 64
    fp_linked = "5" * 64
    repo.upsert_notice(fp_plain, notice_attrs(status: "skipped"))
    repo.upsert_notice(fp_linked, notice_attrs(status: "skipped", cal_event_id: "gcal-1", sync_status: "synced"))

    expect(repo.delete_skipped_notices).to be >= 1
    expect(repo.get_notice(fp_plain)).to be_nil
    expect(repo.get_notice(fp_linked)).not_to be_nil
  end

  it "merge_batch folds sources into the target in one transaction" do
    source_fp = "6" * 64
    target_fp = "7" * 64
    repo.upsert_notice(source_fp, notice_attrs(title: "Source"))
    repo.upsert_notice(target_fp, notice_attrs(title: "Target"))

    merged = repo.merge_notices_batch([source_fp], target_fp)

    expect(merged[:fingerprint]).to eq(target_fp)
    expect(repo.get_notice(source_fp)[:status]).to eq("merged")
  end

  it "round-trips empty settings children (key present, reads back [])" do
    repo.save_children([])
    expect(repo.family_settings.children).to eq([])
    expect(repo.family_settings.default_year_groups).to eq([])

    repo.save_children([{ name: "Mia", year_group: "Year 3" }])
    expect(repo.family_settings.children).to eq([{ name: "Mia", year_group: "Year 3" }])
  end

  it "increments, reads and clears rate-limit entries" do
    store = repo.rate_limits
    expect(store.increment("emu-key", 1, expires_in: 60)).to eq(1)
    expect(store.increment("emu-key", 1, expires_in: 60)).to eq(2)
    expect(store.read("emu-key")).to eq(2)
    store.clear
    expect(store.read("emu-key")).to be_nil
  end

  it "bumps session revocation versions" do
    expect(repo.session_min_version("sub-1")).to eq(0)
    first = repo.revoke_sessions!("sub-1")
    expect(repo.session_min_version("sub-1", fresh: true)).to eq(first)
    expect(repo.revoke_sessions!("sub-1")).to be > first
  end

  it "creates and reads a routine via a non-transactional set" do
    attrs = {
      title: "Library Day", year_groups: ["Year 2"], days_of_week: ["TU"],
      effective_label: "Term 2", start_date: "2026-04-20", end_date: "2026-06-26", reminder_time: "07:00"
    }
    created = repo.create_routine(attrs)

    expect(repo.get_routine(created[:fingerprint])[:title]).to eq("Library Day")
  end

  it "reads every page of a plain collection query" do
    paging_client = SchoolBell::Store::FirestoreRestClient.new(
      project_id: ENV.fetch("FIRESTORE_PROJECT_ID", "schoolbell-local"),
      emulator_host: ENV.fetch("FIRESTORE_EMULATOR_HOST", nil), page_size: 2
    )
    collection = paging_client.col("#{prefix}paging")
    ids = %w[a b c d e]
    ids.each { |id| collection.doc(id).set({ title: id }) }

    expect(collection.get.map(&:document_id)).to eq(ids)
  end

  it "reads every page of the stores' cursor paging" do
    stub_const("SchoolBell::Store::NoticeStore::MAX_LIST_LIMIT", 2)
    stub_const("SchoolBell::Store::NewsletterStore::MAX_LIST_LIMIT", 2)
    fingerprints = %w[8 9 a b c].map { |digit| digit * 64 }
    fingerprints.each do |fingerprint|
      repo.upsert_notice(fingerprint, notice_attrs)
      repo.save_newsletter(fingerprint, status: "ok")
    end

    expect(repo.list_notices.map { |notice| notice[:fingerprint] }).to include(*fingerprints)
    expect(repo.list_newsletters.map { |newsletter| newsletter[:sha256] }).to include(*fingerprints)
  end
end
