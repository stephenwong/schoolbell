# frozen_string_literal: true

module FakeFirestore
  Snapshot = Struct.new(:data, :document_id) do
    def exists? = !data.nil?
  end

  class Doc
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
    def initialize(store, name, filters = [])
      @store = store
      @name = name
      @filters = filters
    end

    def doc(id) = Doc.new(@store, @name, id)

    def where(field, _operator, value)
      self.class.new(@store, @name, @filters + [[field.to_sym, value]])
    end

    def get
      docs = (@store[@name] || {}).select do |_id, data|
        @filters.all? { |field, val| data[field] == val }
      end

      docs.map { |id, data| Snapshot.new(data.dup, id) }
    end
  end

  class Tx
    def get(doc_ref) = doc_ref.get
    def set(doc_ref, payload, merge: false) = doc_ref.set(payload, merge: merge)
  end

  class Client
    def initialize(mem) = @mem = mem
    def col(name) = Col.new(@mem, name)
    def transaction = yield Tx.new
  end
end
