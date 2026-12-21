# frozen_string_literal: true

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
end
