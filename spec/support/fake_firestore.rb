# frozen_string_literal: true

module FakeFirestore
  Snapshot = Struct.new(:data, :document_id) do
    def exists? = !data.nil?
  end

  class Doc
    attr_reader :col_name, :doc_id

    def initialize(store, col_name, doc_id)
      @store = store
      @col_name = col_name
      @doc_id = doc_id
    end

    def get
      data = @store.dig(@col_name, @doc_id)
      Snapshot.new(data&.dup, @doc_id)
    end

    def set(attrs, merge: false)
      @store[@col_name] ||= {}
      normalized = attrs.transform_keys(&:to_sym)
      existing = @store[@col_name][@doc_id]
      @store[@col_name][@doc_id] = merge && existing ? existing.merge(normalized) : normalized
    end

    def update(attrs)
      raise "Not found" unless @store.dig(@col_name, @doc_id)

      @store[@col_name][@doc_id] = @store[@col_name][@doc_id].merge(attrs.transform_keys(&:to_sym))
    end

    def delete
      @store[@col_name]&.delete(@doc_id)
    end
  end

  class Col
    def initialize(store, name, state = {})
      @store = store
      @name = name
      @filters = state.fetch(:filters, [])
      @limit_count = state[:limit_count]
      @order_field = state[:order_field]
      @start_after_id = state[:start_after_id]
    end

    def doc(id) = Doc.new(@store, @name, id)

    SUPPORTED_OPERATORS = [:==, "=="].freeze

    def where(field, operator, value)
      unless SUPPORTED_OPERATORS.include?(operator)
        raise ArgumentError, "Unsupported FakeFirestore where operator: #{operator.inspect}"
      end

      spawn(filters: @filters + [[field.to_sym, value]])
    end

    def limit(count)
      spawn(limit_count: count)
    end

    def order_by(field, _direction = nil)
      spawn(order_field: field.to_sym)
    end

    # Cursor pagination support: accepts a document id or a snapshot and
    # resumes strictly after it in ascending document-id order (the only
    # ordering the fake needs to model for __name__ cursors).
    def start_after(value)
      if @order_field && @order_field != :__name__
        raise ArgumentError, "FakeFirestore start_after requires __name__ ordering (got #{@order_field.inspect})"
      end

      cursor_id = value.respond_to?(:document_id) ? value.document_id : value.to_s
      spawn(start_after_id: cursor_id)
    end

    def get
      docs = (@store[@name] || {}).select do |_id, data|
        @filters.all? { |field, val| data[field] == val }
      end

      snaps = docs.map { |id, data| Snapshot.new(data.dup, id) }
      snaps = sort_snaps(snaps) if @order_field
      snaps = snaps.reject { |snap| snap.document_id <= @start_after_id } if @start_after_id
      @limit_count ? snaps.first(@limit_count) : snaps
    end

    private

    def spawn(filters: @filters, limit_count: @limit_count, order_field: @order_field,
              start_after_id: @start_after_id)
      self.class.new(@store, @name, { filters: filters, limit_count: limit_count,
                                      order_field: order_field, start_after_id: start_after_id })
    end

    def sort_snaps(snaps)
      return snaps.sort_by(&:document_id) if @order_field == :__name__

      snaps.sort_by { |snap| snap.data[@order_field].to_s }
    end
  end

  class Tx
    def get(doc_ref) = doc_ref.get
    def set(doc_ref, payload, merge: false) = doc_ref.set(payload, merge: merge)
    def update(doc_ref, payload) = doc_ref.update(payload)
    def delete(doc_ref) = doc_ref.delete
  end

  class Batch
    def initialize(store)
      @store = store
      @ops = []
    end

    def set(doc_ref, attrs, merge: false)
      @ops << [:set, doc_ref, attrs, merge]
      self
    end

    def update(doc_ref, attrs, **_opts)
      @ops << [:update, doc_ref, attrs]
      self
    end

    def delete(doc_ref, **_opts)
      @ops << [:delete, doc_ref]
      self
    end

    def commit
      overlay = overlay_store
      @ops.each { |operation| apply_op(operation, overlay) }
      @store.replace(overlay)
      self
    end

    private

    # Preflight the whole batch against an overlay copy so a failing op
    # (e.g. update on a missing document) raises before the real store is
    # touched, matching real WriteBatch atomicity.
    def overlay_store
      @store.each_with_object({}) do |(col_name, docs), copy|
        copy[col_name] = (docs || {}).transform_values { |data| data.is_a?(Hash) ? data.dup : data }
      end
    end

    def apply_op(operation, overlay)
      doc_ref = Doc.new(overlay, operation[1].col_name, operation[1].doc_id)
      case operation[0]
      when :set then doc_ref.set(operation[2], merge: operation[3])
      when :update then doc_ref.update(operation[2])
      when :delete then doc_ref.delete
      end
    end
  end

  class Client
    def initialize(mem) = @mem = mem
    def col(name) = Col.new(@mem, name)
    def transaction = yield Tx.new
    def get_all(*docs) = docs.map(&:get)

    def batch
      batch = Batch.new(@mem)
      yield batch
      batch.commit
    end
  end
end
