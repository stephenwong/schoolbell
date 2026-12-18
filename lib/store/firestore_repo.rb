# frozen_string_literal: true

require "google/cloud/firestore"

module SchoolBell
  module Store
    class NotFoundError < StandardError; end

    class FirestoreRepo
      TTL_DAYS = 90
      SECONDS_PER_DAY = 86_400
      MUTABLE_NOTICE_FIELDS = %i[
        title start_date end_date start_time end_time all_day
        year_groups location action_required deadline
      ].freeze
      UPSERTABLE_NOTICE_FIELDS = (MUTABLE_NOTICE_FIELDS + %i[
        status cal_event_id newsletter_sha256 sync_status confidence source_quote section_name needs_review
      ]).freeze

      attr_reader :prefix

      def initialize(client: nil, project_id: ENV.fetch("FIRESTORE_PROJECT_ID", nil),
                     prefix: ENV.fetch("FIRESTORE_PREFIX", ""))
        @client = client || Google::Cloud::Firestore.new(project_id: project_id)
        @prefix = prefix.to_s
      end

      def collection_name(base)
        "#{@prefix}#{base}"
      end

      # Newsletters: {prefix}newsletters/{sha256}
      def get_newsletter(sha256)
        fetch_record("newsletters", sha256) { |id, data| normalize_newsletter(id, data) }
      end

      def list_newsletters
        col("newsletters").get.map { |snap| normalize_newsletter(snap.document_id, snap.data) }
      end

      def save_newsletter(sha256, attrs)
        data = symbolize_keys(attrs)
        now = Time.now.utc
        payload = {
          sha256: sha256.to_s, source_url: data[:source_url], newsletter_title: data[:newsletter_title],
          char_count: data[:char_count], byte_size: data[:byte_size], model_used: data[:model_used],
          status: data[:status], error_reason: data[:error_reason], parsed_at: data[:parsed_at], updated_at: now
        }.compact
        payload[:error_reason] = data[:error_reason] if data.key?(:error_reason)

        normalize_newsletter(sha256.to_s, transactional_upsert(col("newsletters").doc(sha256.to_s), payload, now))
      end

      # Notices: {prefix}notices/{fingerprint}
      def get_notice(fingerprint)
        fetch_record("notices", fingerprint) { |id, data| normalize_notice(id, data) }
      end

      def list_notices(newsletter_sha256: nil)
        query = col("notices")
        query = query.where(:newsletter_sha256, :==, newsletter_sha256.to_s) if newsletter_sha256
        query.get.map { |snap| normalize_notice(snap.document_id, snap.data) }
      end

      def upsert_notice(fingerprint, attrs)
        data = symbolize_keys(attrs)
        now = Time.now.utc
        payload = extract_notice_payload(fingerprint.to_s, data).merge(updated_at: now)
        doc_ref = col("notices").doc(fingerprint.to_s)
        normalize_notice(fingerprint.to_s, transactional_upsert(doc_ref, payload, now))
      end

      def update_notice_fields(fingerprint, params)
        update_existing_notice(fingerprint, filter_mutable_notice_fields(params))
      end

      def update_notice_sync(fingerprint, status: nil, cal_event_id: nil, sync_status: nil)
        updates = { status: status, cal_event_id: cal_event_id, sync_status: sync_status }.compact
        update_existing_notice(fingerprint, updates)
      end

      # OAuth tokens: {prefix}oauth_tokens/{sub} (NO calendar_id field)
      def get_oauth_token(sub)
        fetch_record("oauth_tokens", sub) { |id, data| normalize_oauth_token(id, data) }
      end

      def upsert_oauth_token(sub:, email:, encrypted_refresh_token: nil, **attrs)
        doc_ref = col("oauth_tokens").doc(sub.to_s)
        now = Time.now.utc

        @client.transaction do |tx|
          existing = tx.get(doc_ref)
          existing_data = existing.exists? ? symbolize_keys(existing.data) : {}

          refresh_token = encrypted_refresh_token || existing_data[:encrypted_refresh_token]
          payload = {
            sub: sub.to_s, email: email.to_s, encrypted_refresh_token: refresh_token,
            access_token: attrs[:access_token], expires_at: attrs[:expires_at],
            scope: attrs[:scope], updated_at: now
          }.compact

          tx.set(doc_ref, payload, merge: true)
          normalize_oauth_token(sub.to_s, existing_data.merge(payload))
        end
      end

      def delete_oauth_token(sub)
        col("oauth_tokens").doc(sub.to_s).delete
      end

      # Usage counters: {prefix}usage_counters/{YYYY-MM-DD}
      def get_usage_counter(date_key)
        fetch_record("usage_counters", date_key) { |id, data| normalize_usage_counter(id, data) }
      end

      def touch_usage_counter(date_key, gemini_calls:, now: Time.now.utc)
        expires_at = now + (TTL_DAYS * SECONDS_PER_DAY)
        payload = {
          date: date_key.to_s,
          gemini_calls: Integer(gemini_calls),
          expires_at: expires_at,
          updated_at: now
        }
        col("usage_counters").doc(date_key.to_s).set(payload, merge: true)
        normalize_usage_counter(date_key.to_s, payload)
      end

      private

      def col(base)
        @client.col(collection_name(base))
      end

      def fetch_record(collection_base, id)
        snap = col(collection_base).doc(id.to_s).get
        return nil unless snap.exists?

        yield(snap.document_id, snap.data)
      end

      def update_existing_notice(fingerprint, updates)
        doc_ref = col("notices").doc(fingerprint.to_s)
        snap = doc_ref.get
        raise NotFoundError, "Notice #{fingerprint} not found" unless snap.exists?

        payload = updates.merge(updated_at: Time.now.utc)
        doc_ref.update(payload)

        normalize_notice(snap.document_id, symbolize_keys(snap.data).merge(payload))
      end

      def transactional_upsert(doc_ref, payload, now)
        @client.transaction do |tx|
          existing = tx.get(doc_ref)
          existing_data = existing.exists? ? symbolize_keys(existing.data) : {}
          write_payload = payload.merge(created_at: existing_data.fetch(:created_at, now))
          tx.set(doc_ref, write_payload, merge: true)
          existing_data.merge(write_payload)
        end
      end

      def symbolize_keys(hash)
        hash.transform_keys(&:to_sym)
      end

      def filter_mutable_notice_fields(params)
        symbolize_keys(params).slice(*MUTABLE_NOTICE_FIELDS)
      end

      def extract_notice_payload(fingerprint, data)
        { fingerprint: fingerprint }.merge(data.slice(*UPSERTABLE_NOTICE_FIELDS))
      end

      def normalize_newsletter(id, raw)
        data = symbolize_keys(raw)
        {
          sha256: id,
          source_url: data[:source_url],
          newsletter_title: data[:newsletter_title],
          char_count: data[:char_count],
          byte_size: data[:byte_size],
          model_used: data[:model_used],
          status: data[:status] || "ok",
          error_reason: data[:error_reason],
          parsed_at: data[:parsed_at],
          created_at: data[:created_at],
          updated_at: data[:updated_at]
        }
      end

      def normalize_notice(id, raw)
        data = symbolize_keys(raw)
        {
          fingerprint: id, title: data[:title], start_date: data[:start_date], end_date: data[:end_date],
          start_time: data[:start_time], end_time: data[:end_time],
          all_day: data.fetch(:all_day, false) == true, year_groups: Array(data[:year_groups]),
          location: data[:location], action_required: data.fetch(:action_required, false) == true,
          deadline: data[:deadline], status: data[:status] || "pending", cal_event_id: data[:cal_event_id],
          newsletter_sha256: data[:newsletter_sha256], sync_status: data[:sync_status] || "unsynced",
          confidence: data[:confidence], source_quote: data[:source_quote], section_name: data[:section_name],
          needs_review: data[:needs_review], created_at: data[:created_at], updated_at: data[:updated_at]
        }
      end

      def normalize_oauth_token(id, raw)
        data = symbolize_keys(raw)
        {
          sub: id,
          email: data[:email],
          encrypted_refresh_token: data[:encrypted_refresh_token],
          access_token: data[:access_token],
          expires_at: data[:expires_at],
          scope: data[:scope],
          updated_at: data[:updated_at]
        }
      end

      def normalize_usage_counter(id, raw)
        data = symbolize_keys(raw)
        {
          date: id,
          gemini_calls: data.fetch(:gemini_calls, 0),
          expires_at: data[:expires_at],
          updated_at: data[:updated_at]
        }
      end
    end
  end
end
