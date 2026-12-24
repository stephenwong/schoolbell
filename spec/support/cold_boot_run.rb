# frozen_string_literal: true

require "open3"

# Runs spec/support/subprocess/cold_boot.rb once per test process.
module ColdBootRun
  ROOT = File.expand_path("../..", __dir__)

  # A real config.ru boot builds the default Firestore client, which raises without
  # credentials on CI runners. The emulator host makes building it credential-free;
  # no RPC happens, so nothing needs to listen on that port.
  def self.result
    @result ||= Open3.capture3(
      TEST_ENV.merge("BUNDLE_GEMFILE" => File.join(ROOT, "Gemfile"),
                     "FIRESTORE_EMULATOR_HOST" => "127.0.0.1:8085", "GOOGLE_APPLICATION_CREDENTIALS" => nil),
      "bundle", "exec", "ruby", "spec/support/subprocess/cold_boot.rb", chdir: ROOT
    )
  end
end
