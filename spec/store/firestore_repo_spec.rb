# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/store/firestore_repo"

RSpec.describe SchoolBell::Store::FirestoreRepo do
  let(:store) { {} }

  let(:fake_doc_class) do
    Class.new do
      def initialize(store, col_name, doc_id)
        @store = store
        @col_name = col_name
        @doc_id = doc_id
      end

      def get
        data = @store.dig(@col_name, @doc_id)
        Struct.new(:data, :document_id) do
          def exists?
            !data.nil?
          end
        end.new(data&.dup, @doc_id)
      end

      def set(attrs, merge: false)
        @store[@col_name] ||= {}
        normalized = attrs.transform_keys(&:to_sym)
        existing = @store[@col_name][@doc_id]
        @store[@col_name][@doc_id] = merge && existing ? existing.merge(normalized) : normalized
      end

      def update(attrs)
        raise "Document not found" unless @store.dig(@col_name, @doc_id)

        @store[@col_name][@doc_id] = @store[@col_name][@doc_id].merge(attrs.transform_keys(&:to_sym))
      end

      def delete
        @store[@col_name]&.delete(@doc_id)
      end
    end
  end

  let(:fake_col_class) do
    Class.new do
      def initialize(store, col_name, doc_klass, filters = [])
        @store = store
        @col_name = col_name
        @doc_klass = doc_klass
        @filters = filters
      end

      def doc(doc_id)
        @doc_klass.new(@store, @col_name, doc_id)
      end

      def where(field, _operator, value)
        self.class.new(@store, @col_name, @doc_klass, @filters + [[field.to_sym, value]])
      end

      def get
        docs = (@store[@col_name] || {}).select do |_id, data|
          @filters.all? { |field, val| data[field] == val }
        end

        docs.map do |id, data|
          Struct.new(:data, :document_id) do
            def exists?
              true
            end
          end.new(data.dup, id)
        end
      end
    end
  end

  let(:fake_client) do
    col_klass = fake_col_class
    doc_klass = fake_doc_class
    mem = store
    tx_klass = Class.new do
      def initialize(mem_store, col_klass_ref, doc_klass_ref)
        @mem = mem_store
        @col_klass = col_klass_ref
        @doc_klass = doc_klass_ref
      end

      def get(doc_ref)
        doc_ref.get
      end

      def set(doc_ref, attrs, merge: false)
        doc_ref.set(attrs, merge: merge)
      end
    end

    Class.new do
      define_method(:initialize) do
        @mem = mem
        @col_klass = col_klass
        @doc_klass = doc_klass
        @tx_klass = tx_klass
      end

      def col(name)
        @col_klass.new(@mem, name, @doc_klass)
      end

      def transaction
        yield @tx_klass.new(@mem, @col_klass, @doc_klass)
      end
    end.new
  end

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

      expect(store.keys).to contain_exactly(
        "staging_newsletters",
        "staging_notices",
        "staging_oauth_tokens",
        "staging_usage_counters"
      )
    end
  end

  describe "newsletters" do
    it "saves and reads a newsletter with expand-and-contract tolerance" do
      repo.save_newsletter("sha256hex", { newsletter_title: "Week 3", char_count: 4200, extra_legacy: "ignored" })
      store["staging_newsletters"]["sha256hex"][:future_field] = "v8"

      record = repo.get_newsletter("sha256hex")
      expect(record[:sha256]).to eq("sha256hex")
      expect(record[:newsletter_title]).to eq("Week 3")
      expect(record[:char_count]).to eq(4200)
      expect(record).not_to have_key(:future_field)
    end

    it "preserves created_at when updating an existing newsletter" do
      first = repo.save_newsletter("sha256hex", { newsletter_title: "Week 3", page_count: 4 })
      updated = repo.save_newsletter("sha256hex", { newsletter_title: "Week 3 Revised", page_count: 5 })

      expect(updated[:created_at]).to eq(first[:created_at])
      expect(updated[:newsletter_title]).to eq("Week 3 Revised")
    end

    it "returns nil when newsletter does not exist" do
      expect(repo.get_newsletter("missing")).to be_nil
    end

    it "lists newsletters with status, error_reason, model_used, and parsed_at" do
      now = Time.now.utc
      repo.save_newsletter("sha1", { newsletter_title: "Week 1", status: "ok", model_used: "gemini-3.5-flash-lite",
                                     parsed_at: now })
      repo.save_newsletter("sha2", { source_url: "https://school.test/n.pdf", status: "failed",
                                     error_reason: "Quota exceeded" })

      list = repo.list_newsletters
      expect(list.size).to eq(2)
      failed = list.find { |n| n[:sha256] == "sha2" }
      expect(failed[:status]).to eq("failed")
      expect(failed[:error_reason]).to eq("Quota exceeded")
    end

    it "clears error_reason when explicitly saved with error_reason: nil on retry" do
      repo.save_newsletter("sha-retry", status: "failed", error_reason: "Quota exceeded")
      retried = repo.save_newsletter("sha-retry", status: "ok", error_reason: nil)

      expect(retried[:error_reason]).to be_nil
      expect(repo.get_newsletter("sha-retry")[:error_reason]).to be_nil
    end

    it "wraps save_newsletter and upsert_notice in a Firestore transaction" do
      expect(fake_client).to receive(:transaction).twice.and_call_original
      repo.save_newsletter("sha-tx", status: "ok")
      repo.upsert_notice("fp-tx", title: "Assembly", start_date: "2026-05-01")
    end
  end

  describe "notices and mass-assignment protection" do
    before do
      repo.upsert_notice("fp-immutable-1", {
                           title: "Book Week",
                           start_date: "2026-08-17",
                           all_day: true,
                           year_groups: ["K-6"],
                           status: "pending",
                           newsletter_sha256: "sha-orig",
                           sync_status: "unsynced",
                           cal_event_id: nil
                         })
    end

    it "reads notices tolerantly even if optional fields are missing or extra fields exist" do
      store["staging_notices"]["fp-immutable-1"] = { title: "Minimal", unknown_v9_col: 123 }
      notice = repo.get_notice("fp-immutable-1")

      expect(notice[:fingerprint]).to eq("fp-immutable-1")
      expect(notice[:title]).to eq("Minimal")
      expect(notice[:year_groups]).to eq([])
      expect(notice[:all_day]).to be(false)
      expect(notice).not_to have_key(:unknown_v9_col)
    end

    it "returns nil when notice does not exist" do
      expect(repo.get_notice("nonexistent")).to be_nil
    end

    it "lists notices and filters by newsletter_sha256" do
      repo.upsert_notice("fp-2", { title: "Swimming", newsletter_sha256: "sha-other" })

      all = repo.list_notices
      expect(all.map { |n| n[:fingerprint] }).to contain_exactly("fp-immutable-1", "fp-2")

      filtered = repo.list_notices(newsletter_sha256: "sha-orig")
      expect(filtered.map { |n| n[:fingerprint] }).to eq(["fp-immutable-1"])
    end

    it "updates only allowlisted mutable fields in place and keeps fingerprint immutable" do
      updated = repo.update_notice_fields("fp-immutable-1", {
                                            "title" => "Book Week Parade",
                                            "location" => "School Hall",
                                            "action_required" => true,
                                            "deadline" => "2026-08-10",
                                            "status" => "approved",
                                            "cal_event_id" => "hacked-cal-id",
                                            "newsletter_sha256" => "hacked-sha",
                                            "sync_status" => "synced",
                                            "fingerprint" => "hacked-fp"
                                          })

      expect(updated[:fingerprint]).to eq("fp-immutable-1")
      expect(updated[:title]).to eq("Book Week Parade")
      expect(updated[:location]).to eq("School Hall")
      expect(updated[:action_required]).to be(true)
      expect(updated[:deadline]).to eq("2026-08-10")
      expect(updated[:status]).to eq("pending")
      expect(updated[:cal_event_id]).to be_nil
      expect(updated[:newsletter_sha256]).to eq("sha-orig")
      expect(updated[:sync_status]).to eq("unsynced")
    end

    it "raises NotFoundError when updating a nonexistent notice" do
      expect { repo.update_notice_fields("missing-fp", { title: "X" }) }
        .to raise_error(SchoolBell::Store::NotFoundError)
    end

    it "updates sync metadata via explicit update_notice_sync and raises NotFoundError if missing" do
      repo.update_notice_sync("fp-immutable-1", status: "approved", cal_event_id: "gcal-123", sync_status: "synced")
      notice = repo.get_notice("fp-immutable-1")

      expect(notice[:status]).to eq("approved")
      expect(notice[:cal_event_id]).to eq("gcal-123")
      expect(notice[:sync_status]).to eq("synced")

      expect { repo.update_notice_sync("missing-fp", status: "approved") }
        .to raise_error(SchoolBell::Store::NotFoundError)
    end

    it "preserves created_at when upserting an existing notice" do
      first = repo.get_notice("fp-immutable-1")
      updated = repo.upsert_notice("fp-immutable-1", { title: "Book Week Updated" })

      expect(updated[:created_at]).to eq(first[:created_at])
      expect(updated[:title]).to eq("Book Week Updated")
    end
  end

  describe "oauth_tokens" do
    let(:encrypted_token) do
      { ciphertext: "ct1", iv: "iv1", auth_tag: "tag1", key_version: 1 }
    end

    it "stores oauth token without calendar_id field" do
      repo.upsert_oauth_token(
        sub: "sub-1",
        email: "parent1@household.test",
        encrypted_refresh_token: encrypted_token,
        scope: "openid email profile https://www.googleapis.com/auth/calendar.events"
      )

      raw = store["staging_oauth_tokens"]["sub-1"]
      expect(raw).not_to have_key(:calendar_id)
      expect(raw[:email]).to eq("parent1@household.test")
      expect(raw[:encrypted_refresh_token]).to eq(encrypted_token)
    end

    it "never overwrites an existing encrypted_refresh_token with nil" do
      repo.upsert_oauth_token(
        sub: "sub-1",
        email: "parent1@household.test",
        encrypted_refresh_token: encrypted_token,
        scope: "openid email"
      )

      repo.upsert_oauth_token(
        sub: "sub-1",
        email: "parent1@household.test",
        encrypted_refresh_token: nil,
        scope: "openid email profile https://www.googleapis.com/auth/calendar.events"
      )

      token = repo.get_oauth_token("sub-1")
      expect(token[:encrypted_refresh_token]).to eq(encrypted_token)
      expect(token[:scope]).to include("calendar.events")
    end

    it "returns nil when oauth token does not exist and supports deletion" do
      expect(repo.get_oauth_token("missing")).to be_nil

      repo.upsert_oauth_token(sub: "sub-1", email: "parent1@household.test", encrypted_refresh_token: encrypted_token)
      repo.delete_oauth_token("sub-1")
      expect(repo.get_oauth_token("sub-1")).to be_nil
    end
  end

  describe "usage_counters" do
    it "stores usage counter with 90-day expires_at TTL" do
      now = Time.utc(2026, 5, 1, 10, 0, 0)
      repo.touch_usage_counter("2026-05-01", gemini_calls: 3, now: now)

      counter = repo.get_usage_counter("2026-05-01")
      expect(counter[:date]).to eq("2026-05-01")
      expect(counter[:gemini_calls]).to eq(3)
      expect(counter[:expires_at]).to eq(now + (90 * 86_400))
    end

    it "returns nil when usage counter does not exist" do
      expect(repo.get_usage_counter("2099-01-01")).to be_nil
    end
  end
end
