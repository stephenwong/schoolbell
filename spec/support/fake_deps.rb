# frozen_string_literal: true

require "stringio"
require_relative "../../app"

module FakeFirestore
  class Doc
    def initialize(store, col_name, doc_id)
      @store = store
      @col_name = col_name
      @doc_id = doc_id
    end

    def get
      data = @store.dig(@col_name, @doc_id)
      Struct.new(:data, :document_id) do
        def exists? = !data.nil?
      end.new(data&.dup, @doc_id)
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
    def initialize(store, name)
      @store = store
      @name = name
    end

    def doc(id) = Doc.new(@store, @name, id)

    def where(field, _operator, value)
      docs = (@store[@name] || {}).select { |_k, v| v[field.to_sym] == value }
      Struct.new(:docs) do
        def get = docs.map { |id, data| Struct.new(:data, :document_id) { def exists? = true }.new(data, id) }
      end.new(docs)
    end

    def get
      (@store[@name] || {}).map do |id, data|
        Struct.new(:data, :document_id) { def exists? = true }.new(data, id)
      end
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

module FakeDepsHelper
  def build_test_deps
    mem_store = {}
    cfg = SchoolBell::Config.new(ENV)
    repo = SchoolBell::Store::FirestoreRepo.new(client: FakeFirestore::Client.new(mem_store), prefix: "test_")
    cipher = SchoolBell::Auth::TokenCipher.new(key: cfg.token_encryption_key, key_version: 1)
    logger = SchoolBell::Security::LogRedactor.new(io: StringIO.new)
    mocks = build_service_mocks

    deps = {
      config: cfg, logger: logger, repo: repo, token_cipher: cipher,
      oauth: mocks[:oauth], url_fetcher: mocks[:url_fetcher],
      html_extractor: SchoolBell::Ingestion::HtmlExtractor.new,
      gemini_client: mocks[:gemini_client], sanitizer: SchoolBell::Extraction::Sanitizer.new,
      sync_service_factory: ->(_token) { mocks[:sync_service] }
    }
    [deps, mocks.merge(store: mem_store)]
  end

  def build_service_mocks
    {
      oauth: instance_double(SchoolBell::Auth::GoogleOAuth),
      url_fetcher: instance_double(SchoolBell::Ingestion::UrlFetcher),
      gemini_client: instance_double(SchoolBell::Extraction::GeminiClient),
      sync_service: instance_double(SchoolBell::Calendar::SyncService)
    }
  end

  def extract_csrf_token(html)
    match = html.match(/<meta name="csrf-token" content="([^"]+)"/)
    match ? match[1] : nil
  end

  def sign_in_via_callback(oauth, sub: "sub-parent-1", refresh_token_present: true)
    allow(oauth).to receive(:authorization_url).and_return(
      url: "https://accounts.google.com/o/oauth2/v2/auth?state=s1",
      state: "s1", nonce: "n1", code_verifier: "cv1"
    )
    allow(oauth).to receive(:exchange_code).and_return(
      sub: sub, email: "parent1@household.test", access_token: "ya29.test",
      expires_in: 3600, scope: "openid email profile https://www.googleapis.com/auth/calendar.events",
      refresh_token_present: refresh_token_present
    )

    get "/auth/login"
    get "/auth/callback", code: "auth-code", state: "s1"
  end
end
