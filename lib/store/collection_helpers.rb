# frozen_string_literal: true

module SchoolBell
  module Store
    module CollectionHelpers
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

      def symbolize_keys(hash)
        hash.transform_keys(&:to_sym)
      end
    end
  end
end
