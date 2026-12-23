# frozen_string_literal: true

require "spec_helper"
require_relative "support/fake_deps"

RSpec.describe SchoolBell::Container do
  include_context "rack app with fake deps"

  describe "Container.default_deps config ownership" do
    it "raises ArgumentError when called with a different config after building for another" do
      SchoolBell::Container.instance_variable_set(:@default_deps, nil)
      allow(SchoolBell::Container).to receive(:build_default_deps).and_return(deps)
      owner_cfg = deps[:config]
      other_cfg = Object.new

      expect(SchoolBell::Container.default_deps(owner_cfg)).to equal(deps)
      expect(SchoolBell::Container.default_deps(owner_cfg)).to equal(deps)
      expect { SchoolBell::Container.default_deps(other_cfg) }
        .to raise_error(ArgumentError, /different config/)
    ensure
      SchoolBell::Container.instance_variable_set(:@default_deps, nil)
    end
  end

  describe ".build_default_deps" do
    it "wires default production dependencies including GeminiClient and SyncService factory" do
      allow(SchoolBell::Store::FirestoreRepo).to receive(:build_default_client)
        .with(deps[:config].firestore_project_id, logger: anything)
        .and_return(FakeFirestore::Client.new({}))
      built_deps = SchoolBell::Container.build_default_deps(deps[:config])

      expect(built_deps[:gemini_client]).to be_a(SchoolBell::Extraction::GeminiClient)
      # The nil-override (config.ru) path in rack_app uses default_deps[:repo].rate_limits;
      # this asserts that half of the wiring here and the override half in the
      # "Rate limiter store wiring" spec above.
      expect(built_deps[:repo].rate_limits).to be_a(SchoolBell::Store::RateLimitStore)
      expect(built_deps[:repo].rate_limits.increment("k", 1, expires_in: 60)).to eq(1)
      expect(built_deps[:url_fetcher].instance_variable_get(:@logger)).to eq(built_deps[:logger])
      expect(built_deps[:gemini_client].instance_variable_get(:@quota_breaker))
        .to equal(built_deps[:decisions_client].instance_variable_get(:@quota_breaker))
      cal_sync = built_deps[:sync_service_factory].call("ya29.tok")
      expect(cal_sync).to be_a(SchoolBell::Calendar::SyncService)
      expect(built_deps.keys).to match_array(SchoolBell::Container::DEP_KEYS)
    end

    it "builds every production dependency through its real constructor" do
      allow(SchoolBell::Store::FirestoreRepo).to receive(:build_default_client).and_return(FakeFirestore::Client.new({}))
      built_deps = SchoolBell::Container.build_default_deps(deps[:config])

      built = SchoolBell::Container::DEP_KEYS.to_h { |key| [key, built_deps[key].class.name] }

      expect(built).to include(
        oauth: "SchoolBell::Auth::GoogleOAuth", html_extractor: "SchoolBell::Ingestion::HtmlExtractor",
        duplicate_matcher: "SchoolBell::Dedup::DuplicateMatcher",
        notice_deduplicator: "SchoolBell::Dedup::NoticeDeduplicator",
        sanitizer: "SchoolBell::Extraction::Sanitizer", ingestion_pipeline: "SchoolBell::Ingestion::Pipeline"
      )
      expect(built.values).to all(be_a(String).and(satisfy { |name| name != "NilClass" }))
    end

    it "builds fake deps with the same dependency key contract as production" do
      expect(deps.keys).to match_array(SchoolBell::Container::DEP_KEYS)
      expect(SchoolBell::Container.validate_deps!(deps)).to eq(deps)
    end

    it "validates missing and unexpected dependency keys" do
      expect { SchoolBell::Container.validate_deps!(deps.except(:repo)) }
        .to raise_error(ArgumentError, /missing: repo/)
      expect { SchoolBell::Container.validate_deps!(deps.merge(extra_key: true)) }
        .to raise_error(ArgumentError, /unexpected: extra_key/)
      expect { SchoolBell::Container.validate_deps!(deps.except(:repo).merge(extra_key: true)) }
        .to raise_error(ArgumentError) do |error|
          expect(error.message).to include("missing: repo", "unexpected: extra_key")
        end
    end

    it "rejects nil and non-Hash deps with ArgumentError instead of NoMethodError" do
      expect { SchoolBell::Container.validate_deps!(nil) }
        .to raise_error(ArgumentError, /Invalid dependency keys/)
      expect { SchoolBell::Container.validate_deps!("deps") }
        .to raise_error(ArgumentError, /Invalid dependency keys/)
      expect { SchoolBell::Container.validate_deps!([]) }
        .to raise_error(ArgumentError, /Invalid dependency keys/)
    end

    it "rejects nil-valued deps naming the nil-valued keys" do
      expect { SchoolBell::Container.validate_deps!(deps.merge(repo: nil, logger: nil)) }
        .to raise_error(ArgumentError) do |error|
          expect(error.message).to include("Invalid dependency keys (nil values: logger, repo)")
        end
      expect { SchoolBell::Container.validate_deps!(deps.except(:repo).merge(logger: nil)) }
        .to raise_error(ArgumentError) do |error|
          expect(error.message).to include("missing: repo", "nil values: logger")
        end
    end

    it "rejects string-keyed dependency hashes instead of coercing keys" do
      string_keys = SchoolBell::Container::DEP_KEYS.to_h { |key| [key.to_s, true] }

      expect { SchoolBell::Container.validate_deps!(string_keys) }
        .to raise_error(ArgumentError, /missing: config.*unexpected: config/m)
      expect { SchoolBell::Container::DepsInjector.new(nil, string_keys) }
        .to raise_error(ArgumentError, /Invalid dependency keys/)
    end
  end
end
