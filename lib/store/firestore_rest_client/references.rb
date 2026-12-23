# frozen_string_literal: true

module SchoolBell
  module Store
    class FirestoreRestClient
      class Collection
        def initialize(client, name, state = {})
          @client = client
          @name = name
          @filters = state.fetch(:filters, [])
          @limit_count = state[:limit_count]
          @order_field = state[:order_field]
          @start_after_value = state[:start_after_value]
        end

        def doc(id)
          Document.new(@client, @name, id.to_s)
        end

        def where(field, operator, value)
          raise ArgumentError, "Unsupported where operator: #{operator.inspect}" unless [:==, "=="].include?(operator)

          spawn(filters: @filters + [[field.to_s, value]])
        end

        def order_by(field, direction = nil)
          if direction && !direction.to_s.downcase.start_with?("a")
            raise ArgumentError, "Unsupported order_by direction: #{direction.inspect}"
          end

          spawn(order_field: field.to_s)
        end

        def limit(count)
          spawn(limit_count: Integer(count))
        end

        def start_after(value)
          spawn(start_after_value: value)
        end

        def get
          @client.run_query(@name, filters: @filters, order_field: @order_field,
                                   limit_count: @limit_count, start_after: @start_after_value)
        end

        private

        def spawn(**updates)
          state = { filters: @filters, limit_count: @limit_count, order_field: @order_field,
                    start_after_value: @start_after_value }.merge(updates)
          self.class.new(@client, @name, state)
        end
      end

      class Document
        attr_reader :collection_name, :document_id

        def initialize(client, collection_name, document_id)
          @client = client
          @collection_name = collection_name
          @document_id = document_id
        end

        def relative_path
          "#{@collection_name}/#{@document_id}"
        end

        def name
          @client.document_name(relative_path)
        end

        def get
          @client.get_document(relative_path)
        end

        def set(attrs, merge: false)
          @client.write_document(name, attrs, merge: merge)
        end

        def update(attrs)
          @client.update_document(name, attrs)
        end

        def delete
          @client.delete_document(name)
        end
      end

      class Transaction
        attr_reader :writes

        def initialize(client, transaction_id)
          @client = client
          @transaction_id = transaction_id
          @writes = []
          @buffered = {}
        end

        def get(doc_ref)
          snapshot = @client.get_document(doc_ref.relative_path, transaction: @transaction_id)
          apply_buffered(doc_ref.name, snapshot)
        end

        def set(doc_ref, attrs, merge: false)
          buffer_set(doc_ref.name, attrs, merge: merge)
          @writes << @client.set_write(doc_ref.name, attrs, merge: merge)
          nil
        end

        def update(doc_ref, attrs)
          buffer_set(doc_ref.name, attrs, merge: true)
          @writes << @client.update_write(doc_ref.name, attrs, precondition: true)
          nil
        end

        def delete(doc_ref)
          @buffered[doc_ref.name] = :deleted
          @writes << { "delete" => doc_ref.name }
          nil
        end

        private

        def buffer_set(name, attrs, merge:)
          normalized = attrs.to_h { |k, v| [k.to_sym, v] }
          @buffered[name] = next_buffered(@buffered[name], normalized, merge)
        end

        # Delete-then-merge-set resurrects attrs-only, matching
        # FakeFirestore (delete removes the document before the
        # merge-set creates it again).
        def next_buffered(current, normalized, merge)
          return normalized if !merge || current == :deleted
          return current.merge(normalized) if current.is_a?(Hash)
          return [:merge, current.last.merge(normalized)] if current.is_a?(Array) && current.first == :merge

          [:merge, normalized]
        end

        def apply_buffered(name, snapshot)
          buffered = @buffered[name]
          return snapshot if buffered.nil?
          return Snapshot.new(nil, snapshot.document_id) if buffered == :deleted
          return Snapshot.new(buffered.dup, snapshot.document_id) if buffered.is_a?(Hash)
          return snapshot unless buffered.is_a?(Array) && buffered.first == :merge

          data = snapshot.exists? ? snapshot.data.merge(buffered.last) : buffered.last.dup
          Snapshot.new(data, snapshot.document_id)
        end
      end
    end
  end
end
