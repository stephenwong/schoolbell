# frozen_string_literal: true

# Stub/seed helpers for the NoticeDeduplicator specs (#125, #126, #127,
# #216). Host groups must provide `repo`, `decisions_client`, and `fp`
# (see notice_deduplicator_context). Probabilities-shaped, transitive,
# bogus-choice, and new_item blocks stay inline in the specs — only the
# single-question choice-pick family goes through stub_decisions_pick.
module DeduperDecisionsHelper
  # Single-question family: answers the first questions key with a
  # choice/confidence pick. With `prefix:`, the first criteria key
  # starting with that prefix is picked (criteria order puts candidate
  # ids before "new_item", matching the hand-rolled stubs); without it,
  # the first non-"new_item" key. An optional block runs as a side
  # effect (title/deadline assertions, in-flight repo mutations) with
  # the decide kwargs before the answer is built.
  def stub_decisions_pick(client, prefix: nil, confidence: 0.95, &side_effect)
    allow(client).to receive(:decide) do |input: nil, questions: nil, **kwargs|
      side_effect&.call(input: input, questions: questions, **kwargs)
      q_key = questions.keys.first
      criteria = questions[q_key][:criteria]
      picked = prefix ? criteria.keys.find { |k| k.start_with?(prefix) } : criteria.keys.find { |k| k != "new_item" }
      { q_key => { "choice" => picked, "confidence" => confidence } }
    end
  end

  # Each-question variant: every question picks the candidate whose
  # criteria title equals `title` (the criteria title->id inversion the
  # failure examples hand-rolled ~4 times).
  def stub_decisions_pick_by_title(client, title:, confidence: 0.95)
    allow(client).to receive(:decide) do |questions:, **|
      answers = {}
      questions.each do |q_key, q_body|
        by_title = q_body[:criteria].invert
        answers[q_key] = { "choice" => by_title[title], "confidence" => confidence }
      end
      answers
    end
  end

  # Per-item repo failure (#126): wraps the real method and raises only
  # for `failing_fp`, delegating otherwise. Handles both the positional
  # `(src, tgt)` and keyword `(src, **kwargs)` originals. `error:` is a
  # String (raised as RuntimeError), an exception instance/class, or a
  # callable building the exception from the failing fingerprint. Three
  # typed examples (merge/skip/flag) stay separate in the spec — this
  # helper only shares the stubbing mechanics.
  def stub_repo_failure(repo, method, failing_fp, error: "transient Firestore failure")
    allow(repo).to receive(method).and_wrap_original do |original, src, *args, **kwargs|
      raise repo_failure_error(error, src) if src == failing_fp

      original.call(src, *args, **kwargs)
    end
  end

  def seed_notice(char, **overrides)
    attrs = { status: "pending", start_date: "2026-12-20" }.merge(overrides)
    repo.upsert_notice(fp(char), **attrs)
    fp(char)
  end

  def upsert_sport_routine(char = "r", **overrides)
    attrs = { title: "Sport Uniform", days_of_week: ["MO"], year_groups: ["Year 2"], status: "pending" }
            .merge(overrides)
    repo.upsert_routine(fp(char), attrs)
  end

  # Quote fixtures (#209): exactly `count` normalized tokens from
  # non-stop words, mirroring DuplicateMatcherFixtures#quote_with_tokens.
  def quote_with_tokens(count)
    %w[band concert semester friday hall evening recital choir students families welcome join]
      .first(count).join(" ")
  end

  def band_concert_quote
    quote_with_tokens(SchoolBell::Calendar::DuplicateMatcherFallback::MIN_QUOTE_TOKENS)
  end

  # Movable clock for the #13 in-flight deadline pair (#216 only — the
  # counting_clock threshold examples keep their own mechanism).
  # Returns [clock, base, advance], where advance.call(t) moves the
  # clock's current reading to t.
  def mutable_clock
    base = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    current = base
    clock = -> { current }
    advance = ->(value) { current = value }
    [clock, base, advance]
  end

  private

  def repo_failure_error(error, src)
    case error
    when Proc then error.call(src)
    when Class then error.new("Source notice #{src} already merged into another event")
    else error
    end
  end
end
