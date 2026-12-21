# frozen_string_literal: true

require "date"

module SchoolBell
  module Store
    class NotFoundError < StandardError; end

    module CollectionHelpers
      SECONDS_PER_DAY = 86_400
      DATE_ANCHORED_TTL_DAYS = 180
      MIN_TTL_DAYS = 30

      def collection_name(base)
        "#{@prefix}#{base}"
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

      def transactional_upsert(doc_ref, payload, now)
        @client.transaction do |tx|
          existing = tx.get(doc_ref)
          exists = existing.exists?
          existing_data = exists ? symbolize_keys(existing.data) : {}
          write_payload = payload.merge(created_at: existing_data.fetch(:created_at, now))
          write_payload = yield(existing_data, write_payload, exists) if block_given?
          tx.set(doc_ref, write_payload, merge: true)
          existing_data.merge(write_payload)
        end
      end

      def preserve_existing_fields!(payload, existing_data, fields)
        fields.each do |field|
          payload[field] = existing_data[field] if existing_data.key?(field)
        end
        payload
      end

      def compute_expires_at(date_str, now, calendar_linked: false)
        date_str = date_str.to_s.strip
        if date_str.empty?
          return nil if calendar_linked

          return now + (DATE_ANCHORED_TTL_DAYS * SECONDS_PER_DAY)
        end

        parsed = Date.iso8601(date_str)
        anchor = Time.utc(parsed.year, parsed.month, parsed.day) + (DATE_ANCHORED_TTL_DAYS * SECONDS_PER_DAY)
        floor = now + (MIN_TTL_DAYS * SECONDS_PER_DAY)
        [anchor, floor].max
      rescue Date::Error, TypeError
        calendar_linked ? nil : now + (DATE_ANCHORED_TTL_DAYS * SECONDS_PER_DAY)
      end

      def calendar_linked?(data)
        data[:cal_event_id].to_s.strip != "" && data[:sync_status].to_s != "detached"
      end

      def transactional_update(doc_ref, updates, now:, not_found_message:)
        @client.transaction do |tx|
          snap = tx.get(doc_ref)
          raise NotFoundError, not_found_message unless snap.exists?

          existing_data = symbolize_keys(snap.data)
          payload = updates.merge(updated_at: now)
          yield(existing_data, payload) if block_given?
          tx.update(doc_ref, payload)
          [snap.document_id, existing_data.merge(payload)]
        end
      end

      def blank_value?(val)
        val.nil? || (val.is_a?(String) && val.strip.empty?)
      end

      def symbolize_keys(hash)
        hash.transform_keys(&:to_sym)
      end
    end
  end
end
