# frozen_string_literal: true

# Shared fixtures and the match_all harness for the DuplicateMatcher specs
# (#121, #122, #209). Lets are lazy, so specs that do not use a given
# fixture pay nothing for it. Quote helpers build quotes from non-stop
# words only, so the token count after normalization is exactly the
# requested count.
require_relative "../../lib/extraction/open_router_decisions_client"

RSpec.shared_context "duplicate matcher fixtures" do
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

  # Exactly `count` normalized tokens: every word here survives
  # Deduper.normalize_title (none are stop words), so no filler words
  # need to be accounted for.
  def quote_with_tokens(count)
    %w[band concert semester friday hall evening recital choir students families welcome join]
      .first(count).join(" ")
  end

  def band_concert_quote
    quote_with_tokens(SchoolBell::Dedup::DuplicateMatcherFallback::MIN_QUOTE_TOKENS)
  end
end
