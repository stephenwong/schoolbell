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
    def initialize(store, name, filters = [], limit_count = nil)
      @store = store
      @name = name
      @filters = filters
      @limit_count = limit_count
    end

    def doc(id) = Doc.new(@store, @name, id)

    SUPPORTED_OPERATORS = [:==, "=="].freeze

    def where(field, operator, value)
      unless SUPPORTED_OPERATORS.include?(operator)
        raise ArgumentError, "Unsupported FakeFirestore where operator: #{operator.inspect}"
      end

      self.class.new(@store, @name, @filters + [[field.to_sym, value]], @limit_count)
    end

    def limit(count)
      self.class.new(@store, @name, @filters, count)
    end

    def get
      docs = (@store[@name] || {}).select do |_id, data|
        @filters.all? { |field, val| data[field] == val }
      end

      snaps = docs.map { |id, data| Snapshot.new(data.dup, id) }
      @limit_count ? snaps.first(@limit_count) : snaps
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
      @ops.each do |op|
        case op[0]
        when :set then op[1].set(op[2], merge: op[3])
        when :update then op[1].update(op[2])
        when :delete then op[1].delete
        end
      end
      self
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
