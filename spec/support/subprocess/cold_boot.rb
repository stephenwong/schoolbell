# frozen_string_literal: true

# One real config.ru boot, shared by every cold-start check. It reports what the boot
# loaded, then forks once for each cold request script, so that one script's requests
# can't load files for the other.
require "rack"
require "rack/mock"

$stdout.sync = true
rack_app, = Rack::Builder.parse_file("config.ru")
response = Rack::MockRequest.new(rack_app).get("/healthz")
heavy = $LOADED_FEATURES.select do |feature|
  feature.include?("google/cloud/firestore") || feature.include?("google/apis/calendar_v3") ||
    feature.include?("/faraday-") || feature =~ %r{/jwt-[0-9]}
end
puts "HEALTH_STATUS=#{response.status}"
puts "HEAVY_COUNT=#{heavy.size}"
puts heavy.first(5)

%w[cold_newsletter_fetch cold_sync_reconsent].each do |script|
  Process.wait(fork { require_relative script })
  puts "#{script.upcase}_EXIT=#{Process.last_status.exitstatus}"
end
