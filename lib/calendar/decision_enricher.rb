# frozen_string_literal: true

require_relative "field_lookup"

module SchoolBell
  module Calendar
    class DecisionEnricher
      ACTION_REQUIRED_THRESHOLD = 0.50
      WHOLE_SCHOOL_THRESHOLD = 0.75
      MISSING_YEAR_GROUP_THRESHOLD = 0.35
      LIKELY_ROUTINE_THRESHOLD = 0.80
      CATEGORY_CONFIDENCE_THRESHOLD = 0.65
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
        questions["#{id}_act"] = action_question(id) if FieldLookup.non_empty_str(item, :action_required)
        questions["#{id}_all"] = whole_school_question(id) if empty_year_groups?(item)
        questions["#{id}_rtn"] = routine_check_question(id)
        questions["#{id}_cat"] = category_question(id)
      end

      def apply_event(item, id, answers)
        updated = apply_action_gate(item.dup, answers["#{id}_act"])
        updated = apply_whole_school_check(updated, answers["#{id}_all"])
        picked_cat, cat_prob = extract_choice(answers["#{id}_cat"])
        if EVENT_CATEGORIES.key?(picked_cat) && cat_prob >= CATEGORY_CONFIDENCE_THRESHOLD
          updated["category"] = picked_cat
        end
        updated
      end

      def apply_routine_check(item, answer)
        score = extract_noul_score(answer)
        return item unless !score.nil? && score >= LIKELY_ROUTINE_THRESHOLD

        item.merge("likely_routine" => true, "needs_review" => true)
      end

      def append_event_summary(summary, item)
        summary[:start_date] = FieldLookup.non_empty_str(item, :start_date)
        action = FieldLookup.non_empty_str(item, :action_required)
        summary[:action_required] = action if action
        deadline = FieldLookup.non_empty_str(item, :deadline)
        summary[:deadline] = deadline if deadline
        quote = FieldLookup.non_empty_str(item, :source_quote)
        summary[:source_quote] = quote.slice(0, MAX_QUOTE_SUMMARY_LEN) if quote
      end

      def extract_noul_score(answer)
        return answer.to_f if answer.is_a?(Numeric)
        return nil unless answer.is_a?(Hash)

        raw = answer["score"] || answer["noul"] || answer["probability"]
        raw.is_a?(Numeric) ? raw.to_f : Float(raw, exception: false)
      end

      def extract_choice(answer)
        return [nil, 0.0] unless answer.is_a?(Hash)

        choice = answer["choice"] || answer["value"]
        probs = answer["probabilities"]
        prob = answer["confidence"] || answer["probability"] || (probs.is_a?(Hash) ? probs[choice] : nil)
        [choice, prob.to_f]
      end

      def extract_duplicate_choice(answer)
        return [nil, 0.0] unless answer.is_a?(Hash)

        probs = answer["probabilities"]
        return extract_choice(answer) unless probs.is_a?(Hash) && probs.key?("new_item")

        dup_prob = (1.0 - probs["new_item"].to_f).clamp(0.0, 1.0)
        best_id = probs.except("new_item")
                       .max_by { |_, val| val.to_f }
                       &.first
        return [nil, 0.0] unless best_id

        [best_id, dup_prob]
      end

      private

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
        Array(FieldLookup.field(item, :year_groups)).map { |yr| yr.to_s.strip }.reject(&:empty?).empty?
      end
    end
  end
end
