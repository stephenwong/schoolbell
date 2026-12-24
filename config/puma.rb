# frozen_string_literal: true

require "puma/const"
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

# Puma passes the status only when all three parameters are required. 500 and 503
# are faults here. The others (400, 501, 505) are requests Puma could not read,
# whose message goes on to list every header, including the session cookie. Puma
# writes its own line from error.inspect after this, so that is shortened too.
lowlevel_error_handler do |error, _env, status|
  begin
    summary = error.message.to_s.lines(chomp: true).first.to_s
    SchoolBell::Security::LogRedactor.new(io: $stderr).public_send(
      [500, 503].include?(status) ? :error : :warn,
      event: "puma_lowlevel_error",
      message: summary,
      error_class: error.class.name.to_s
    )
    error.define_singleton_method(:inspect) { "#<#{self.class}: #{summary}>" }
  rescue StandardError
    warn("puma_lowlevel_error class=#{error.class}")
  end
  [status, { "content-type" => "text/plain" }, [Puma::HTTP_STATUS_CODES[status].to_s]]
end
