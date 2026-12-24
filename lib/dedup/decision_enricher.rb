# frozen_string_literal: true

require_relative "dedup_policy"
require_relative "../field_lookup"

module SchoolBell
  module Dedup
    class DecisionEnricher
      ACTION_REQUIRED_THRESHOLD = 0.50
      WHOLE_SCHOOL_THRESHOLD = 0.75
      MISSING_YEAR_GROUP_THRESHOLD = 0.35
      LIKELY_ROUTINE_THRESHOLD = 0.80
      CATEGORY_CONFIDENCE_THRESHOLD = 0.65
      # P(new_item) must exceed this when a probabilities answer names no
      # candidates. Coincidentally equal to ACTION_REQUIRED_THRESHOLD but
      # a different semantic gate — never alias the two (#58).
      NEW_ITEM_ONLY_THRESHOLD = 0.5
      MAX_QUOTE_SUMMARY_LEN = 240
      EVENT_CATEGORIES = {
        "sport" => "Sports, athletics, swimming, cross country, walkathon, or gala days.",
        "excursion" => "Excursions, camps, zoos, museums, bus trips, or incursions.",
        "book" => "Books, library, reading, literacy, numeracy, STEM, science, or reports.",
        "holiday" => "Pupil-free days, staff development days, holidays, or first/last day of term.",
        "canteen" => "Canteen specials, lunches, BBQs, sausage sizzles, pizza, or food days.",
        "celebration" => "Assemblies, awards, graduations, concerts, carols, masses, parades, or presentations.",
        "community" => "P&C/P&F, parent meetings, wellbeing, mufti days, fundraising, or uniform/community days.",
        "general" => "Other school events that do not fit the categories above."
      }.freeze

      def add_questions(questions, id, item)
        if FieldLookup.non_empty_str(item, :action_required)
          questions[DedupPolicy.answer_key(id, "act")] = action_question(id)
        end
        questions[DedupPolicy.answer_key(id, "all")] = whole_school_question(id) if empty_year_groups?(item)
        questions[DedupPolicy.answer_key(id, "rtn")] = routine_check_question(id)
        questions[DedupPolicy.answer_key(id, "cat")] = category_question(id)
      end

      def apply_event(item, id, answers)
        updated = apply_action_gate(item.dup, answers[DedupPolicy.answer_key(id, "act")])
        updated = apply_whole_school_check(updated, answers[DedupPolicy.answer_key(id, "all")])
        picked_cat, cat_prob = extract_choice(answers[DedupPolicy.answer_key(id, "cat")])
        if EVENT_CATEGORIES.key?(picked_cat) && cat_prob >= CATEGORY_CONFIDENCE_THRESHOLD
          updated["category"] = picked_cat
        end
        updated
      end

      def apply_routine_check(item, answer)
        score = extract_noul_score(answer)
        return item unless score && score >= LIKELY_ROUTINE_THRESHOLD

        item.merge("likely_routine" => true, "needs_review" => true)
      end

      def append_event_summary(summary, item)
        summary[:start_date] = FieldLookup.non_empty_str(item, :start_date)
        time = FieldLookup.non_empty_str(item, :start_time)
        summary[:start_time] = time if time
        action = FieldLookup.non_empty_str(item, :action_required)
        summary[:action_required] = action if action
        deadline = FieldLookup.non_empty_str(item, :deadline)
        summary[:deadline] = deadline if deadline
        quote = FieldLookup.non_empty_str(item, :source_quote)
        summary[:source_quote] = quote.slice(0, MAX_QUOTE_SUMMARY_LEN) if quote
      end

      def extract_noul_score(answer)
        return safe_probability(answer) if answer.is_a?(Numeric)
        return nil unless answer.is_a?(Hash)

        raw = answer["score"] || answer["noul"] || answer["probability"]
        safe_probability(raw)
      end

      # Nil-returning coercion for Decisions probability values: accepts
      # Numerics and numeric strings; rejects bools/containers/non-numeric
      # strings/NaN/Infinity with nil instead of raising.
      def safe_probability(value)
        prob = value.is_a?(Numeric) ? value.to_f : Float(value, exception: false)
        prob&.finite? ? prob.clamp(0.0, 1.0) : nil
      end

      def extract_choice(answer)
        return [nil, 0.0] unless answer.is_a?(Hash)

        choice = answer["choice"] || answer["value"]
        [choice, resolved_choice_probability(answer, choice) || 0.0]
      end

      # Returns [candidate_id, individual_probability] for the argmax
      # candidate. Aggregate existence probability (1 - P(new_item)) is
      # deliberately NOT returned here; see
      # extract_duplicate_aggregate_probability for flagging-only use.
      def extract_duplicate_choice(answer)
        return [nil, 0.0] unless answer.is_a?(Hash)

        probs = answer["probabilities"]
        return extract_choice(answer) unless probs.is_a?(Hash) && probs.key?(DedupPolicy::NEW_ITEM_CHOICE_ID)
        return [nil, 0.0] if safe_probability(probs[DedupPolicy::NEW_ITEM_CHOICE_ID]).nil?

        candidates = usable_candidate_probabilities(probs)
        return [nil, 0.0] if candidates.empty?

        candidates.max_by { |_, prob| prob }
      end

      # Aggregate "some duplicate exists" probability, 1 - P(new_item),
      # or nil when the probabilities shape is malformed. Callers may use
      # this only to flag possible duplicates, never to auto-merge/drop.
      def extract_duplicate_aggregate_probability(answer)
        return nil unless answer.is_a?(Hash)

        probs = answer["probabilities"]
        return nil unless probs.is_a?(Hash) && probs.key?(DedupPolicy::NEW_ITEM_CHOICE_ID)

        new_prob = safe_probability(probs[DedupPolicy::NEW_ITEM_CHOICE_ID])
        return nil if new_prob.nil? || usable_candidate_probabilities(probs).empty?

        (1.0 - new_prob).clamp(0.0, 1.0)
      end

      # True when a _dup answer is usable for the given shortlist ids
      # (candidate ids; "new_item" is always allowed): either a
      # choice/confidence answer naming an allowed id with a usable
      # probability, or a probabilities hash with a usable new_item
      # probability, only allowed candidate keys, and (when candidate
      # keys are present) at least one usable candidate probability; with
      # no candidate keys, P(new_item) must exceed NEW_ITEM_ONLY_THRESHOLD.
      def usable_duplicate_answer?(answer, allowed_ids)
        return false unless answer.is_a?(Hash)

        allowed = Array(allowed_ids).map(&:to_s) | [DedupPolicy::NEW_ITEM_CHOICE_ID]
        probs = answer["probabilities"]
        if probs.is_a?(Hash) && probs.key?(DedupPolicy::NEW_ITEM_CHOICE_ID)
          return usable_probabilities_answer?(probs, allowed)
        end

        choice = answer["choice"] || answer["value"]
        return false unless choice.is_a?(String) && allowed.include?(choice)

        !resolved_choice_probability(answer, choice).nil?
      end

      private

      # Raw resolved probability for a choice (confidence, else
      # probability, else probabilities[choice]), including nil when
      # unusable — callers decide between the 0.0 fallback (extract_choice)
      # and the nil check (usable_duplicate_answer?), #58.
      def resolved_choice_probability(answer, choice)
        probs = answer["probabilities"]
        raw = answer["confidence"] || answer["probability"] || (probs.is_a?(Hash) ? probs[choice] : nil)
        safe_probability(raw)
      end

      def usable_candidate_probabilities(probs)
        probs.except(DedupPolicy::NEW_ITEM_CHOICE_ID).filter_map do |id, value|
          prob = safe_probability(value)
          [id, prob] if prob
        end
      end

      def usable_probabilities_answer?(probs, allowed)
        new_prob = safe_probability(probs[DedupPolicy::NEW_ITEM_CHOICE_ID])
        return false if new_prob.nil?

        candidates = probs.except(DedupPolicy::NEW_ITEM_CHOICE_ID)
        return false unless candidates.keys.all? { |id| allowed.include?(id.to_s) }
        return new_prob > NEW_ITEM_ONLY_THRESHOLD if candidates.empty?

        candidates.any? { |_, value| safe_probability(value) }
      end

      def action_question(id)
        { type: "noul",
          instructions: "Does event #{id} require a concrete parent action beforehand " \
                        "(permission slip, payment, RSVP, order, or special gear)?" }
      end

      def whole_school_question(id)
        { type: "noul", instructions: "Is event #{id} for the whole school (all year groups K-6)?" }
      end

      def routine_check_question(id)
        { type: "noul",
          instructions: "Is event #{id} actually a recurring weekly student routine rather than a one-off event?" }
      end

      def category_question(id)
        { type: "choice", instructions: "Which category icon best fits event #{id}?", criteria: EVENT_CATEGORIES }
      end

      def apply_action_gate(item, answer)
        return item unless FieldLookup.non_empty_str(item, :action_required)
        return item if FieldLookup.non_empty_str(item, :deadline)

        score = extract_noul_score(answer)
        !score.nil? && score < ACTION_REQUIRED_THRESHOLD ? item.merge("action_required" => nil) : item
      end

      def apply_whole_school_check(item, answer)
        return item unless empty_year_groups?(item)

        score = extract_noul_score(answer)
        return item if score.nil?
        return item.merge("year_groups" => ["Whole School"]) if score >= WHOLE_SCHOOL_THRESHOLD
        return item.merge("needs_review" => true) if score < MISSING_YEAR_GROUP_THRESHOLD

        item
      end

      def empty_year_groups?(item)
        FieldLookup.clean_list(FieldLookup.field(item, :year_groups)).empty?
      end
    end
  end
end
