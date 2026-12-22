# frozen_string_literal: true

module GeminiHttpClientSpecHelpers
  def stub_success(endpoint:, body:, api_key: nil, &matcher)
    stub = stub_request(:post, endpoint)
    stub = if api_key
             stub.with(
               headers: { "Content-Type" => "application/json", "x-goog-api-key" => api_key }, &matcher
             )
           elsif matcher
             stub.with(&matcher)
           else
             stub
           end
    stub.to_return(status: 200, body: body, headers: { "Content-Type" => "application/json" })
  end

  # rubocop:disable-next Metrics/ParameterLists
  def expect_sanitized_http_error(error_class:, status:, includes: [], excludes: [], api_key: nil,
                                  endpoint: nil, body: nil, &request)
    stub = nil
    stub = stub_request(:post, endpoint).to_return(status: status, body: body) if endpoint
    all_excludes = api_key ? [*excludes, api_key] : excludes

    expect(&request).to raise_error(error_class) do |err|
      expect(err.message).to include("HTTP #{status}")
      includes.each { |fragment| expect(err.message).to include(fragment) }
      all_excludes.each { |fragment| expect(err.message).not_to include(fragment) }
    end
    stub
  end

  def faraday_test_connection(base_url:, open_timeout:, read_timeout:, &)
    stubs = Faraday::Adapter::Test::Stubs.new(&)
    Faraday.new(url: base_url) do |faraday|
      faraday.options.open_timeout = open_timeout
      faraday.options.timeout = read_timeout
      faraday.adapter :test, stubs
    end
  end

  def clock_advanced_on_consume!(quota_breaker, advanced_to:)
    now = 0.0
    clock = -> { now }
    allow(quota_breaker).to receive(:consume!) do
      now = advanced_to
      1
    end
    clock
  end

  def expect_malformed_json_error(error_class:, endpoint:, &request)
    stub_request(:post, endpoint).to_return(status: 200, body: "not-json-pii-secret")

    expect(&request).to raise_error(error_class) do |err|
      expect(err.message).not_to include("not-json-pii-secret")
    end
  end

  def expect_invalid_structure_errors(error_class:, endpoint:, bodies:, &request)
    bodies.each do |body|
      stub_request(:post, endpoint).to_return(status: 200, body: body)

      expect(&request).to raise_error(error_class, /response/i)
    end
  end

  def expect_transport_failure(error_class:, endpoint:, &request)
    stub_request(:post, endpoint).to_raise(Faraday::ConnectionFailed.new("connection refused"))

    expect(&request).to raise_error(error_class, /transport error/i)
  end
end
