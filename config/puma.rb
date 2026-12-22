# frozen_string_literal: true

require_relative "../lib/security/log_redactor"
require_relative "../lib/security/body_size_limiter"

min_threads_count = Integer(ENV.fetch("PUMA_MIN_THREADS", "2"))
max_threads_count = Integer(ENV.fetch("PUMA_MAX_THREADS", "10"))
threads min_threads_count, max_threads_count

port ENV.fetch("PORT", "8080")
environment ENV.fetch("RACK_ENV", "production")

first_data_timeout 10
persistent_timeout 15

# Reject oversized bodies on headers before Puma spools them to a tempfile;
# derived from the Rack limiter's constant so the two cannot drift (#58).
http_content_length_limit SchoolBell::Security::BodySizeLimiter::MAX_BYTES

lowlevel_error_handler do |error|
  begin
    SchoolBell::Security::LogRedactor.new(io: $stderr).error(
      event: "puma_lowlevel_error",
      message: error.message.to_s,
      error_class: error.class.name.to_s
    )
  rescue StandardError
    warn("puma_lowlevel_error class=#{error.class}")
  end
  [500, { "content-type" => "text/plain" }, ["Internal Server Error"]]
end
