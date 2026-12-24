# frozen_string_literal: true

require_relative "../../lib/extraction/open_router_decisions_client"
require_relative "quote_fixtures"

# Shared fixtures and the match_all harness for the DuplicateMatcher specs
# (#121, #122, #209). Lets are lazy, so specs that do not use a given
# fixture pay nothing for it. Quote helpers build quotes from non-stop
# words only, so the token count after normalization is exactly the
# requested count.
RSpec.shared_context "duplicate matcher fixtures" do
  include QuoteFixtures

  let(:decisions_client) { instance_double(SchoolBell::Extraction::OpenRouterDecisionsClient) }
  let(:matcher) { SchoolBell::Dedup::DuplicateMatcher.new(decisions_client: decisions_client, enabled: true) }
  let(:fallback_matcher) { SchoolBell::Dedup::DuplicateMatcher.new(decisions_client: nil, enabled: false) }

  let(:base_event) do
    {
      "title" => "Swimming Carnival",
      "start_date" => "2026-11-10",
      "start_time" => "09:00",
      "location" => "Aquatic Centre",
      "year_groups" => ["Year 3", "Year 4"]
    }
  end

  let(:base_routine) do
    {
      "title" => "Sports Uniform Day",
      "days_of_week" => ["TU"],
      "year_groups" => ["Year 3", "Year 4"]
    }
  end

  # rubocop:disable-next Metrics/ParameterLists
  def run_matcher(matcher, events: [], routines: [], existing_notices: [], existing_routines: [], deadline: nil)
    matcher.match_all(
      events: events, routines: routines,
      existing_notices: existing_notices, existing_routines: existing_routines,
      deadline: deadline
    )
  end
end
