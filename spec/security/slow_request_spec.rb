# frozen_string_literal: true

require "spec_helper"
require "json"
require "open3"
require "stringio"
require_relative "../../lib/security/slow_request"
require_relative "../../lib/security/headers"
require_relative "../../lib/security/log_redactor"
require_relative "../support/fake_deps"
require_relative "../support/rack_middleware_helpers"

RSpec.describe SchoolBell::Security::SlowRequest do
  include RackMiddlewareHelpers

  let(:io) { StringIO.new }
  let(:logger) { SchoolBell::Security::LogRedactor.new(io: io) }
  let(:times) { [] }
  let(:clock) { -> { times.shift } }
  let(:middleware) { described_class.new(ok_app, logger: logger, clock: clock) }
  let(:ok_app) { ->(_env) { [200, { "content-type" => "text/plain" }, ["ok"]] } }

  def slow_events
    io.string.lines.filter_map do |line|
      parsed = JSON.parse(line)
      parsed if parsed["event"] == "slow_request"
    end
  end

  it "logs nothing for a fast request but still consumes the first-request flag" do
    times.push(0.0, 0.05, 10.0, 11.5)

    status, = middleware.call(rack_env("PATH_INFO" => "/demo"))
    expect(status).to eq(200)
    expect(slow_events).to be_empty

    middleware.call(rack_env("PATH_INFO" => "/demo"))
    expect(slow_events.length).to eq(1)
    expect(slow_events.first).to include("first_request" => false, "duration_ms" => 1500)
  end

  it "logs a slow first request with method, path, status, duration and first_request flag" do
    times.push(0.0, 1.5)

    status, = middleware.call(rack_env("REQUEST_METHOD" => "GET", "PATH_INFO" => "/demo"))

    expect(status).to eq(200)
    expect(slow_events.length).to eq(1)
    expect(slow_events.first).to include(
      "event" => "slow_request", "method" => "GET", "path" => "/demo",
      "status" => 200, "duration_ms" => 1500, "first_request" => true
    )
  end

  it "logs at exactly the 1000ms threshold" do
    times.push(0.0, 1.0)

    middleware.call(rack_env)
    expect(slow_events.map { |event| event["duration_ms"] }).to eq([1000])
  end

  it "does not log just under the threshold (comparison uses unrounded elapsed)" do
    times.push(0.0, 0.9996)

    middleware.call(rack_env)
    expect(slow_events).to be_empty
  end

  it "still returns the response when the end-of-request clock raises" do
    calls = 0
    raising_clock = lambda do
      calls += 1
      raise StandardError, "clock boom" if calls > 1

      0.0
    end
    stack = described_class.new(ok_app, logger: logger, clock: raising_clock)

    status, = stack.call(rack_env)
    expect(status).to eq(200)
  end

  it "logs the capped PATH_INFO only, never the query string" do
    times.push(0.0, 2.0)
    long_path = "/#{"a" * 300}"

    middleware.call(rack_env("PATH_INFO" => long_path,
                             "QUERY_STRING" => "code=secret-token",
                             "REQUEST_URI" => "/demo?code=secret-token"))

    expect(slow_events.first["path"].length).to eq(256)
    expect(io.string).not_to include("secret-token")
  end

  it "propagates inner exceptions unchanged instead of converting them to a response" do
    times.push(0.0, 1.5)
    raising = described_class.new(->(_env) { raise ArgumentError, "boom" }, logger: logger, clock: clock)

    expect { raising.call(rack_env) }.to raise_error(ArgumentError, "boom")
  end

  it "still returns the response when the logger is nil or raises" do
    times.push(0.0, 1.5)
    nil_logger = described_class.new(ok_app, logger: nil, clock: clock)
    status, = nil_logger.call(rack_env)
    expect(status).to eq(200)

    times.push(0.0, 1.5)
    raising = described_class.new(ok_app, logger: raising_logger(:info), clock: clock)
    status, = raising.call(rack_env)
    expect(status).to eq(200)
  end

  it "times the full stack when placed outside Headers (final 500 after conversion)" do
    times.push(0.0, 1.5)
    inner = SchoolBell::Security::Headers.new(->(_env) { raise StandardError, "boom" }, logger: logger)
    stack = described_class.new(inner, logger: logger, clock: clock)

    status, = stack.call(rack_env("PATH_INFO" => "/demo"))

    expect(status).to eq(500)
    expect(slow_events.length).to eq(1)
    expect(slow_events.first).to include("status" => 500, "duration_ms" => 1500)
  end

  it "marks exactly one first_request under concurrent first hits" do
    concurrent_io = StringIO.new
    concurrent_logger = SchoolBell::Security::LogRedactor.new(io: concurrent_io)
    slow_app = lambda do |_env|
      sleep 0.02
      [200, { "content-type" => "text/plain" }, ["ok"]]
    end
    stack = described_class.new(slow_app, logger: concurrent_logger, threshold_ms: 10)

    threads = 10.times.map { Thread.new { stack.call(rack_env("PATH_INFO" => "/demo")) } }
    threads.each(&:join)

    events = concurrent_io.string.lines.map { |line| JSON.parse(line) }
    slow = events.select { |event| event["event"] == "slow_request" }
    expect(slow.length).to eq(10)
    expect(slow.count { |event| event["first_request"] }).to eq(1)
  end
end

RSpec.describe "app_boot timing line" do
  include_context "rack app with fake deps"

  before do
    skip "config.ru boot audit requires the repo root" unless File.exist?(File.expand_path("../../config.ru", __dir__))
  end

  it "emits exactly one app_boot line with summing segments and clears the timestamps" do
    io = StringIO.new
    test_deps = deps.merge(logger: SchoolBell::Security::LogRedactor.new(io: io))
    now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    SchoolBell::BootTiming.started_at = now - 0.3
    SchoolBell::BootTiming.required_at = now - 0.1

    begin
      SchoolBell::App.rack_app(test_deps)
      SchoolBell::App.rack_app(test_deps)
    ensure
      SchoolBell::BootTiming.take
    end

    boot_events = io.string.lines.filter_map do |line|
      parsed = JSON.parse(line)
      parsed if parsed["event"] == "app_boot"
    end
    expect(boot_events.length).to eq(1)
    event = boot_events.first
    expect(event["require_ms"]).to be_between(190, 400)
    expect(event["deps_ms"]).to be_between(90, 2000)
    expect(event["boot_ms"]).to eq(event["require_ms"] + event["deps_ms"])
  end

  it "emits one app_boot line on a real config.ru boot in a subprocess" do
    repo_root = File.expand_path("../..", __dir__)
    # A real config.ru boot builds the default Firestore client, which
    # raises without credentials on credential-less CI runners. The
    # emulator host makes client construction credential-free; no RPC
    # happens at boot, so nothing needs to listen on that port.
    child_env = TEST_ENV.merge(
      "BUNDLE_GEMFILE" => File.join(repo_root, "Gemfile"),
      "FIRESTORE_EMULATOR_HOST" => "127.0.0.1:8085",
      "GOOGLE_APPLICATION_CREDENTIALS" => nil
    )
    stdout, stderr, status = Open3.capture3(
      child_env,
      "bundle", "exec", "ruby", "-e",
      'require "rack"; Rack::Builder.parse_file("config.ru")',
      chdir: repo_root
    )

    expect(status.success?).to be(true), "subprocess boot failed: #{stderr[0, 500]}"
    boot_events = stdout.lines.filter_map do |line|
      parsed = JSON.parse(line)
      parsed if parsed["event"] == "app_boot"
    rescue JSON::ParserError
      nil
    end
    expect(boot_events.length).to eq(1)
    expect(boot_events.first).to include("require_ms", "deps_ms", "boot_ms")
  end
end
