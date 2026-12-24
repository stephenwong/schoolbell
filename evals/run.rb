# frozen_string_literal: true

# Tests how good an AI model is at SchoolBell's two jobs. Only run it by hand: it costs
# money. docs/runbooks/compare-models.md explains how.
require_relative "lib/command"

begin
  exit(SchoolBell::Evals::Command.new(ARGV).run)
rescue SchoolBell::Evals::Command::Stop, OptionParser::ParseError => e
  abort e.message
end
