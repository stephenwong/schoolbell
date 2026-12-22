# frozen_string_literal: true

require "spec_helper"
require "json"
require "open3"
require_relative "../lib/container"
require_relative "../lib/security/lazy_store"
require_relative "../lib/security/memory_store"

RSpec.describe SchoolBell::LazyDeps do
  let(:build_counts) { Hash.new(0) }
  let(:lazy_deps) do
    counts = build_counts
    builders = SchoolBell::Container::DEP_KEYS.to_h do |key|
      builder = lambda do |_deps|
        counts[key] += 1
        Object.new
      end
      [key, builder]
    end
    described_class.new(builders)
  end

  it "builds each dep on first access only and memoizes identity" do
    expect(build_counts.values.sum).to eq(0)

    first = lazy_deps[:repo]

    expect(build_counts[:repo]).to eq(1)
    expect(build_counts.values.sum).to eq(1)
    expect(lazy_deps[:repo]).to equal(first)
    expect(build_counts[:repo]).to eq(1)
  end

  it "supports builders that depend on sibling deps through the lazy container" do
    seen = nil
    deps = described_class.new(
      config: ->(_d) { :cfg },
      logger: lambda { |d|
        seen = d[:config]
        :log
      }
    )

    expect(deps[:logger]).to eq(:log)
    expect(seen).to eq(:cfg)
  end

  it "raises KeyError for unknown dep keys" do
    expect { lazy_deps[:bogus] }.to raise_error(KeyError, /bogus/)
  end

  it "reports keys without building any dep" do
    expect(lazy_deps.keys).to match_array(SchoolBell::Container::DEP_KEYS)
    expect(lazy_deps.key?(:repo)).to be(true)
    expect(lazy_deps.key?(:bogus)).to be(false)
    expect(build_counts.values.sum).to eq(0)
  end

  it "builds exactly once under concurrent first access" do
    counts = Hash.new(0)
    counter_mutex = Mutex.new
    deps = described_class.new(
      repo: lambda { |_d|
        counter_mutex.synchronize { counts[:repo] += 1 }
        sleep 0.02
        Object.new
      }
    )

    results = 10.times.map { Thread.new { deps[:repo] } }.map(&:value)

    expect(counts[:repo]).to eq(1)
    expect(results.uniq.length).to eq(1)
  end

  it "validates keys only (never values) so validation builds nothing" do
    expect(SchoolBell::Container.validate_deps!(lazy_deps)).to equal(lazy_deps)
    expect(build_counts.values.sum).to eq(0)
  end
end

RSpec.describe SchoolBell::Security::LazyStore do
  let(:delegate_store) { SchoolBell::Security::MemoryStore.new }
  let(:resolve_count) { [0] }
  let(:lazy_store) do
    count = resolve_count
    store = delegate_store
    described_class.new(lambda {
                          count[0] += 1
                          store
                        })
  end

  it "resolves the delegate on first use and memoizes it" do
    expect(resolve_count[0]).to eq(0)

    expect(lazy_store.write("k", 7, expires_in: 60)).to be(true)
    expect(lazy_store.read("k")).to eq(7)
    expect(lazy_store.increment("k", 1, expires_in: 60)).to eq(8)
    lazy_store.delete("k")
    expect(lazy_store.read("k")).to be_nil
    lazy_store.clear
    expect(resolve_count[0]).to eq(1)
  end

  it "resolves exactly once under concurrent first use" do
    threads = 10.times.map { Thread.new { lazy_store.read("k") } }
    threads.each(&:join)

    expect(resolve_count[0]).to eq(1)
  end

  it "propagates resolution failures and retries on the next use (no memoized failure)" do
    attempts = [0]
    flaky = described_class.new(
      lambda {
        attempts[0] += 1
        raise StandardError, "firestore unavailable" if attempts[0] == 1

        delegate_store
      }
    )

    expect { flaky.read("k") }.to raise_error(StandardError, "firestore unavailable")
    expect(flaky.read("k")).to be_nil
    expect(attempts[0]).to eq(2)
  end
end

RSpec.describe "lazy boot (subprocess)" do
  repo_root = File.expand_path("..", __dir__)

  def subprocess_env(repo_root)
    TEST_ENV.merge(
      "BUNDLE_GEMFILE" => File.join(repo_root, "Gemfile"),
      "FIRESTORE_EMULATOR_HOST" => "127.0.0.1:8085",
      "GOOGLE_APPLICATION_CREDENTIALS" => nil
    )
  end

  it "loads no heavy SDK features at boot and /healthz builds none of them" do
    script = <<~RUBY
      require_relative "app"
      require "rack/mock"
      rack_app = SchoolBell::App.rack_app
      response = Rack::MockRequest.new(rack_app).get("/healthz")
      heavy = $LOADED_FEATURES.select do |feature|
        feature.include?("google/cloud/firestore") || feature.include?("google/apis/calendar_v3") ||
          feature.include?("/faraday-") || feature =~ %r{/jwt-[0-9]}
      end
      puts "HEALTH_STATUS=\#{response.status}"
      puts "HEAVY_COUNT=\#{heavy.size}"
      puts heavy.first(5)
    RUBY
    stdout, stderr, status = Open3.capture3(
      subprocess_env(repo_root), "bundle", "exec", "ruby", "-e", script, chdir: repo_root
    )

    expect(status.success?).to be(true), "boot audit subprocess failed: #{stderr[0, 500]}"
    expect(stdout).to include("HEALTH_STATUS=200", "HEAVY_COUNT=0")
  end

  it "cold newsletter fetch resolves ingestion constants without loading the pipeline" do
    stdout, stderr, status = Open3.capture3(
      subprocess_env(repo_root), "bundle", "exec", "ruby", "spec/support/subprocess/cold_newsletter_fetch.rb",
      chdir: repo_root
    )

    expect(status.success?).to be(true), "cold fetch subprocess failed:\n#{stderr[0, 800]}\n#{stdout[0, 800]}"
    expect(stdout).to include("FETCH_STATUS=422", "FETCH_ERROR_PREFIX=true", "PIPELINE_FILE_LOADED=false")
  end

  it "cold calendar sync with revoked token returns the reconsent redirect without loading the sync factory" do
    stdout, stderr, status = Open3.capture3(
      subprocess_env(repo_root), "bundle", "exec", "ruby", "spec/support/subprocess/cold_sync_reconsent.rb",
      chdir: repo_root
    )

    expect(status.success?).to be(true), "cold sync subprocess failed:\n#{stderr[0, 800]}\n#{stdout[0, 800]}"
    expect(stdout).to include("SYNC_STATUS=302", "SYNC_LOCATION=/auth/login?reconsent=1",
                              "FACTORY_CALLED=false", "SYNC_FILE_LOADED=false")
  end
end
