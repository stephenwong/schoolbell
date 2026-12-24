# frozen_string_literal: true

require "logger"

module RackMiddlewareHelpers
  def pass_through_app
    ->(_env) { [200, { "content-type" => "text/plain" }, ["ok"]] }
  end

  def rack_env(overrides = {})
    {
      "REQUEST_METHOD" => "GET",
      "PATH_INFO" => "/",
      "QUERY_STRING" => ""
    }.merge(overrides)
  end

  def parsed_json(body)
    JSON.parse(body.to_s)
  end

  def raising_logger(level)
    logger = instance_double(Logger, level => nil)
    allow(logger).to receive(level).and_raise(StandardError, "log boom")
    logger
  end
end
