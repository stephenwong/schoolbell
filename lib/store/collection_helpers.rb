# frozen_string_literal: true

require "date"
require_relative "../field_lookup"
require_relative "hash_helpers"
require_relative "retention"

module SchoolBell
  module Store
    class NotFoundError < StandardError; end

    module CollectionHelpers
      include HashHelpers
      include Retention

      SECONDS_PER_DAY = Retention::SECONDS_PER_DAY
      DATE_ANCHORED_TTL_DAYS = Retention::DATE_ANCHORED_TTL_DAYS
      MIN_TTL_DAYS = Retention::MIN_TTL_DAYS
      WEEK_SECONDS = Retention::WEEK_SECONDS

      def initialize(client:, prefix:)
        @client = client
        @prefix = prefix
      end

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

      # Saves nothing and returns nil if the block returns nil.
      def transactional_upsert(doc_ref, payload, now)
        @client.transaction do |tx|
          existing = tx.get(doc_ref)
          exists = existing.exists?
          existing_data = exists ? symbolize_keys(existing.data) : {}
          write_payload = payload.merge(created_at: existing_data.fetch(:created_at, now))
          write_payload = yield(existing_data, write_payload, exists) if block_given?
          next nil unless write_payload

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

      def calendar_linked?(data)
        FieldLookup.calendar_linked?(data)
      end

      def read_in_transaction(transaction, doc_ref, not_found_message)
        snap = transaction.get(doc_ref)
        raise NotFoundError, not_found_message unless snap.exists?

        [snap.document_id, symbolize_keys(snap.data)]
      end

      def transactional_update(doc_ref, updates, now:, not_found_message:)
        @client.transaction do |tx|
          doc_id, existing_data = read_in_transaction(tx, doc_ref, not_found_message)
          payload = updates.merge(updated_at: now)
          yield(existing_data, payload) if block_given?
          tx.update(doc_ref, payload)
          [doc_id, existing_data.merge(payload)]
        end
      end

      # Transactional compare-and-swap update: yields the freshly read
      # existing data (symbolized keys) and applies `updates` only when the
      # block returns truthy. Returns [document_id, merged_data] when the
      # write was applied, nil when the predicate rejected it. Raises
      # NotFoundError when the document is missing, mirroring
      # transactional_update.
      def conditional_transactional_update(doc_ref, updates, now:, not_found_message:)
        @client.transaction do |tx|
          doc_id, existing_data = read_in_transaction(tx, doc_ref, not_found_message)
          next nil unless yield(existing_data)

          payload = updates.merge(updated_at: now)
          tx.update(doc_ref, payload)
          [doc_id, existing_data.merge(payload)]
        end
      end

      # Collects every snapshot in a collection via internal cursor paging
      # (pages of `page_size`, ordered by document id with a start_after
      # cursor on the last id of each page) so callers are not limited to a
      # single page. Callers filter the returned snapshots as they need.
      def fetch_all_pages(collection_base, page_size:)
        snapshots = []
        last_id = nil
        loop do
          page_query = col(collection_base).order_by(:__name__).limit(page_size)
          page_query = page_query.start_after(last_id) if last_id
          page = page_query.get.to_a
          break if page.empty?

          snapshots.concat(page)
          break if page.size < page_size

          last_id = page.last.document_id
        end
        snapshots
      end
    end
  end
end
