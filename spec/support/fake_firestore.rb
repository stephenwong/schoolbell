# frozen_string_literal: true

module FakeFirestore
  Snapshot = Struct.new(:data, :document_id) do
    def exists? = !data.nil?
  end

  # Field names come back as symbols at every level, as from the real client.
  def self.as_stored(value)
    case value
    when Hash then value.to_h { |key, item| [key.to_sym, as_stored(item)] }
    when Array then value.map { |item| as_stored(item) }
    else value
    end
  end

  # Like Firestore, refuses a read or write that goes around an open
  # transaction, and any use of a transaction after it has closed.
  class Store
    def initialize(mem)
      @mem = mem
      # Per thread, so requests served side by side don't see each other's.
      @key = :"fake_firestore_open_#{object_id}"
    end

    def data
      raise "FakeFirestore: read or write outside the open transaction" if Thread.current[@key]

      @mem
    end

    def inside
      was_open = Thread.current[@key]
      Thread.current[@key] = false
      yield
    ensure
      Thread.current[@key] = was_open
    end

    def transaction
      tx = Tx.new(self)
      snapshot = deep_dup(data)
      committed = false
      Thread.current[@key] = true
      result = yield tx
      committed = true
      result
    ensure
      if snapshot
        Thread.current[@key] = false
        tx.close
        @mem.replace(snapshot) unless committed
      end
    end

    private

    def deep_dup(value)
      case value
      when Hash then value.each_with_object({}) { |(key, val), copy| copy[deep_dup(key)] = deep_dup(val) }
      when Array then value.map { |entry| deep_dup(entry) }
      when String then value.dup
      else value
      end
    end
  end

  class Doc
    attr_reader :col_name, :doc_id

    def initialize(store, col_name, doc_id)
      @store = store
      @col_name = col_name
      @doc_id = doc_id
    end

    def get
      data = @store.data.dig(@col_name, @doc_id)
      Snapshot.new(data&.dup, @doc_id)
    end

    def set(attrs, merge: false)
      docs = (@store.data[@col_name] ||= {})
      normalized = FakeFirestore.as_stored(attrs)
      existing = docs[@doc_id]
      docs[@doc_id] = merge && existing ? existing.merge(normalized) : normalized
    end

    def update(attrs)
      raise "Not found" unless @store.data.dig(@col_name, @doc_id)

      @store.data[@col_name][@doc_id] = @store.data[@col_name][@doc_id].merge(FakeFirestore.as_stored(attrs))
    end

    def delete
      @store.data[@col_name]&.delete(@doc_id)
    end
  end

  class Col
    def initialize(store, name, state = {})
      @store = store
      @name = name
      @filters = state.fetch(:filters, [])
      @limit_count = state[:limit_count]
      @ordered = state.fetch(:ordered, false)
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

    # The app only orders, and pages, by document id.
    def order_by(field)
      raise ArgumentError, "FakeFirestore only orders by __name__ (got #{field.inspect})" unless field == :__name__

      spawn(ordered: true)
    end

    # Resumes strictly after a document id or snapshot.
    def start_after(value)
      raise ArgumentError, "FakeFirestore start_after requires order_by(:__name__)" unless @ordered

      cursor_id = value.respond_to?(:document_id) ? value.document_id : value.to_s
      spawn(start_after_id: cursor_id)
    end

    def get
      docs = (@store.data[@name] || {}).select do |_id, data|
        @filters.all? { |field, val| data[field] == val }
      end

      snaps = docs.map { |id, data| Snapshot.new(data.dup, id) }
      snaps = snaps.sort_by(&:document_id) if @ordered
      snaps = snaps.reject { |snap| snap.document_id <= @start_after_id } if @start_after_id
      @limit_count ? snaps.first(@limit_count) : snaps
    end

    private

    def spawn(filters: @filters, limit_count: @limit_count, ordered: @ordered,
              start_after_id: @start_after_id)
      self.class.new(@store, @name, { filters: filters, limit_count: limit_count,
                                      ordered: ordered, start_after_id: start_after_id })
    end
  end

  class Tx
    # A Tx built without a store stands for an attempt that is thrown away.
    def initialize(store = nil)
      @store = store
      @closed = false
    end

    def close = @closed = true

    def get(doc_ref) = through { doc_ref.get }
    def set(doc_ref, payload, merge: false) = through { doc_ref.set(payload, merge: merge) }
    def update(doc_ref, payload) = through { doc_ref.update(payload) }
    def delete(doc_ref) = through { doc_ref.delete }

    private

    def through(&)
      raise "FakeFirestore: transaction used after it closed" if @closed

      @store ? @store.inside(&) : yield
    end
  end

  class Client
    def initialize(mem) = @store = Store.new(mem)
    def col(name) = Col.new(@store, name)
    def transaction(&) = @store.transaction(&)
  end
end
