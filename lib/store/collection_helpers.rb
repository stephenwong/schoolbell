# frozen_string_literal: true

module SchoolBell
  module Store
    module CollectionHelpers
      SECONDS_PER_DAY = 86_400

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
          existing_data = existing.exists? ? symbolize_keys(existing.data) : {}
          write_payload = payload.merge(created_at: existing_data.fetch(:created_at, now))
          tx.set(doc_ref, write_payload, merge: true)
          existing_data.merge(write_payload)
        end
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
