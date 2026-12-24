# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "puma"
require "puma/server"

RSpec.describe "config/puma.rb lowlevel_error_handler" do
  def build_puma_handler
    context = Object.new
    handler = nil
    content_length_limit = nil
    threads_args = nil
    %i[port environment first_data_timeout persistent_timeout].each do |method_name|
      context.define_singleton_method(method_name) { |*_args| nil }
    end
    context.define_singleton_method(:threads) { |*args| threads_args = args }
    context.define_singleton_method(:http_content_length_limit) { |value| content_length_limit = value }
    context.define_singleton_method(:lowlevel_error_handler) { |&block| handler = block }
    saved_puma_env = %w[PUMA_MIN_THREADS PUMA_MAX_THREADS].to_h { |key| [key, ENV.fetch(key, nil)] }
    saved_puma_env.each_key { |key| ENV.delete(key) }
    begin
      context.instance_eval(File.read(File.expand_path("../../config/puma.rb", __dir__)), "config/puma.rb")
    ensure
      saved_puma_env.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    end
    { handler: handler, threads_args: threads_args, content_length_limit: content_length_limit }
  end

  it "restores $stderr when the handler raises a non-StandardError" do
    built = build_puma_handler
    original_stderr = $stderr
    $stderr = StringIO.new
    begin
      allow(SchoolBell::Security::LogRedactor).to receive(:new).and_raise(NoMemoryError.new("boom"))
      expect { built.fetch(:handler).call(RuntimeError.new("boom"), {}, 500) }.to raise_error(NoMemoryError)
    ensure
      $stderr = original_stderr
    end
    expect($stderr).to eq(original_stderr)
  end

  it "answers a malformed request with Puma's own status, logged as a warning" do
    handler = build_puma_handler.fetch(:handler)
    # Puma only passes the status to a handler that requires all three.
    expect(handler.arity).to eq(3)

    status = body = nil
    expect { status, _headers, body = handler.call(Puma::HttpParserError.new("bad"), {}, 400) }
      .to output(/"severity":"WARNING".*puma_lowlevel_error/).to_stderr
    expect(status).to eq(400)
    expect(body).to eq(["Bad Request"])
  end

  # Puma's message repeats every header, and Puma logs it again itself after the handler.
  it "keeps the headers of a malformed request out of the app's log line and Puma's own" do
    puma_log = Puma::LogWriter.strings
    server = Puma::Server.new(->(_env) { [200, {}, []] }, nil,
                              log_writer: puma_log, lowlevel_error_handler: build_puma_handler.fetch(:handler))
    port = server.add_tcp_listener("127.0.0.1", 0).addr[1]
    server.run
    reply = nil
    expect do
      TCPSocket.open("127.0.0.1", port) do |socket|
        socket.write("GET /events HTTP/1.1\r\nCookie: __session=SECRET\r\nBad Name: x\r\n\r\n")
        reply = socket.read
      end
      server.stop(true)
    end.to output(include("Bad headers").and(satisfy { |log| !log.include?("SECRET") })).to_stderr
    expect(reply).to start_with("HTTP/1.1 400")
    expect(puma_log.stderr.string).to include("Bad headers")
    expect(puma_log.stderr.string).not_to include("SECRET")
  end

  it "logs low-level errors through LogRedactor with redaction and keeps the 500 response" do
    built = build_puma_handler
    handler = built.fetch(:handler)

    expect(built.fetch(:threads_args)).to eq([2, 10])
    cloud_run = File.read(File.expand_path("../../terraform/cloud_run.tf", __dir__))
    tf_concurrency = cloud_run[/max_instance_request_concurrency\s+=\s+(\d+)/, 1].to_i
    expect(built.fetch(:threads_args).last).to eq(tf_concurrency)
    expect(built.fetch(:content_length_limit)).to eq(SchoolBell::Security::BodySizeLimiter::MAX_BYTES)

    original_stderr = $stderr
    begin
      $stderr = StringIO.new
      status, headers, body = handler.call(RuntimeError.new("parent1@household.test Bearer ya29.secret"), {}, 500)
      logged = $stderr.string
    ensure
      $stderr = original_stderr
    end

    expect(status).to eq(500)
    expect(headers["content-type"]).to eq("text/plain")
    expect(body).to eq(["Internal Server Error"])
    expect(logged).to include("[REDACTED_EMAIL]")
    expect(logged).to include("[REDACTED_TOKEN]")
    expect(logged).not_to include("parent1@household.test")
    expect(logged).not_to include("ya29.secret")
  end
end
