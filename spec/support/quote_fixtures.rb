# frozen_string_literal: true

require_relative "../../lib/dedup/duplicate_matcher/fallback"

# Quotes for the duplicate specs. Every word survives Deduper.normalize_title
# (none are stop words), so the token count is exactly the count asked for.
module QuoteFixtures
  def quote_with_tokens(count)
    %w[band concert semester friday hall evening recital choir students families welcome join]
      .first(count).join(" ")
  end

  def band_concert_quote
    quote_with_tokens(SchoolBell::Dedup::DuplicateMatcherFallback::MIN_QUOTE_TOKENS)
  end
end
