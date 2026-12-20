# frozen_string_literal: true

min_threads_count = Integer(ENV.fetch("PUMA_MIN_THREADS", "2"))
max_threads_count = Integer(ENV.fetch("PUMA_MAX_THREADS", "10"))
threads min_threads_count, max_threads_count

port ENV.fetch("PORT", "8080")
environment ENV.fetch("RACK_ENV", "production")

first_data_timeout 10
persistent_timeout 15

lowlevel_error_handler do |error|
  warn("puma_lowlevel_error class=#{error.class} message=#{error.message}")
  [500, { "content-type" => "text/plain" }, ["Internal Server Error"]]
end
