# frozen_string_literal: true

module GeminiHttpClientSpecHelpers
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
