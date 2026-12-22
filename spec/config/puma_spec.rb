# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe "config/puma.rb lowlevel_error_handler" do
  it "logs low-level errors through LogRedactor with redaction and keeps the 500 response" do
    context = Object.new
    handler = nil
    content_length_limit = nil
    %i[threads port environment first_data_timeout persistent_timeout].each do |method_name|
      context.define_singleton_method(method_name) { |*_args| nil }
    end
    context.define_singleton_method(:http_content_length_limit) { |value| content_length_limit = value }
    context.define_singleton_method(:lowlevel_error_handler) { |&block| handler = block }
    context.instance_eval(File.read(File.expand_path("../../config/puma.rb", __dir__)), "config/puma.rb")

    expect(content_length_limit).to eq(SchoolBell::Security::BodySizeLimiter::MAX_BYTES)

    original_stderr = $stderr
    $stderr = StringIO.new
    status, headers, body = handler.call(RuntimeError.new("parent1@household.test Bearer ya29.secret"))
    logged = $stderr.string
    $stderr = original_stderr

    expect(status).to eq(500)
    expect(headers["content-type"]).to eq("text/plain")
    expect(body).to eq(["Internal Server Error"])
    expect(logged).to include("[REDACTED_EMAIL]")
    expect(logged).to include("[REDACTED_TOKEN]")
    expect(logged).not_to include("parent1@household.test")
    expect(logged).not_to include("ya29.secret")
  end
end
