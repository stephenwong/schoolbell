# frozen_string_literal: true

require "spec_helper"
require "stringio"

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
      expect { built.fetch(:handler).call(RuntimeError.new("boom")) }.to raise_error(NoMemoryError)
    ensure
      $stderr = original_stderr
    end
    expect($stderr).to eq(original_stderr)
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
      status, headers, body = handler.call(RuntimeError.new("parent1@household.test Bearer ya29.secret"))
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
