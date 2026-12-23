# frozen_string_literal: true

module SchoolBell
  module Store
    class FirestoreRestClient
      module Queries
        def run_query(collection_name, filters:, order_field:, limit_count:, start_after:)
          if limit_count
            return run_query_once(collection_name, filters: filters, order_field: order_field,
                                                   limit_count: limit_count, start_after: start_after)
          end

          paginate_query(collection_name, filters: filters, order_field: order_field, start_after: start_after)
        end

        private

        def paginate_query(collection_name, filters:, order_field:, start_after:)
          results = []
          cursor = start_after
          loop do
            page = run_query_once(collection_name, filters: filters, order_field: order_field || "__name__",
                                                   limit_count: @page_size, start_after: cursor)
            results.concat(page)
            break if page.length < @page_size

            cursor = page.last.document_id
          end
          results
        end

        def run_query_once(collection_name, filters:, order_field:, limit_count:, start_after:)
          body = { "structuredQuery" => structured_query(collection_name, filters, order_field, limit_count,
                                                         start_after) }
          entries = perform(:post, "#{documents_base_url}:runQuery", body, nil, retry_on_stale: true)
          Array(entries).filter_map do |entry|
            document = entry["document"]
            next unless document

            Snapshot.new(decode_fields(document["fields"] || {}), basename(document["name"].to_s))
          end
        end

        def structured_query(collection_name, filters, order_field, limit_count, start_after)
          query = { "from" => [{ "collectionId" => collection_name }] }
          query["where"] = where_filter(filters) unless filters.empty?
          query["orderBy"] = [{ "field" => { "fieldPath" => order_field }, "direction" => "ASCENDING" }] if order_field
          query["limit"] = Integer(limit_count) if limit_count
          query["startAt"] = cursor_for(collection_name, start_after) if start_after
          query
        end

        def where_filter(filters)
          encoded = filters.map do |field, value|
            { "fieldFilter" => { "field" => { "fieldPath" => field }, "op" => "EQUAL",
                                 "value" => encode_value(value) } }
          end
          return encoded.first if encoded.length == 1

          { "compositeFilter" => { "op" => "AND", "filters" => encoded } }
        end

        def cursor_for(collection_name, start_after)
          id = start_after.respond_to?(:document_id) ? start_after.document_id : start_after.to_s
          { "values" => [{ "referenceValue" => document_name("#{collection_name}/#{id}") }], "before" => false }
        end
      end
    end
  end
end
