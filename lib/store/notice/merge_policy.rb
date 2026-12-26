# frozen_string_literal: true

require_relative "../../field_lookup"
require_relative "../../validation_constants"
require_relative "../../year_groups"
require_relative "../edited_fields"
require_relative "../hash_helpers"
require_relative "detail_dates"
require_relative "normalizer"

module SchoolBell
  module Store
    module Notice
      module MergePolicy
        extend HashHelpers

        ENRICHABLE_FIELDS = %i[start_time end_time location action_required deadline section_name own_action
                               prep_notes].freeze

        module_function

        def merge_existing_notice_fields!(write_payload, existing_data)
          incoming = write_payload.dup
          changed = preserve_canonical_fields!(write_payload, existing_data)
          changed = true if preserve_blank_enrichable_fields!(write_payload, existing_data)
          keep_timed!(write_payload, incoming, existing_data)
          changed = true if apply_merge_context!(write_payload, existing_data, incoming)
          write_payload[:detail_dates] = DetailDates.combine(write_payload, incoming, existing_data)
          write_payload[:needs_review] = review_mark(existing_data, incoming, changed) if incoming.key?(:needs_review)
          return unless (in_calendar?(existing_data) && changed) || existing_data[:details_updated] == true

          write_payload[:details_updated] = true
        end

        # A mention without a time doesn't make a timed event last all day. If a
        # parent typed the start time, `incoming` has theirs, not the newsletter's.
        def keep_timed!(write_payload, incoming, existing_data)
          return if blank_value?(existing_data[:start_time])
          return unless blank_value?(incoming[:start_time]) || EditedFields.locked(existing_data).include?(:start_time)

          write_payload[:all_day] = existing_data[:all_day]
        end

        # A skipped event can still be in Google Calendar.
        def in_calendar?(data)
          data[:status] == "approved" || FieldLookup.calendar_linked?(data)
        end

        # A detail from a mention that the AI wasn't sure about still needs a look,
        # unless a sure one repeats it. A parent has already looked at an added event.
        def review_mark(existing_data, incoming, changed)
          marked = existing_data[:needs_review]
          return false if existing_data[:status] == "approved"
          return changed || marked if incoming[:needs_review]

          saved, sure = [existing_data, incoming].map { |event| DetailDates.without_same_day_end(event) }
          marked && DetailDates::FIELDS.any? { |field| said?(saved[field]) && !said?(sure[field]) }
        end

        def preserve_canonical_fields!(write_payload, existing_data)
          existing_data = existing_data.merge(end_date: nil) if new_last_day?(write_payload, existing_data)
          dates = fill_dates!(write_payload, existing_data, write_payload)
          write_payload[:title] = existing_data[:title] unless blank_value?(existing_data[:title])
          changed = dates.any? || (blank_value?(existing_data[:title]) && !blank_value?(write_payload[:title]))
          existing_years = Array(existing_data[:year_groups])
          merged_years = existing_years.empty? ? [] : YearGroups.combine(existing_years, write_payload[:year_groups])
          write_payload[:year_groups] = merged_years
          changed || merged_years != existing_years
        end

        # Only a mention that lasts several days itself can shorten or extend an event.
        def new_last_day?(mention, saved)
          mention[:start_date] == saved[:start_date] && mention[:end_date].to_s > mention[:start_date].to_s &&
            mention[:end_date] != saved[:end_date]
        end

        # Writes the kept event's dates, filled in from the other mention, and
        # returns the filled ones. An end date only fits its own start. A single
        # date may be the first of several days.
        def fill_dates!(updates, kept, other)
          undated = blank_value?(kept[:start_date])
          single_date = blank_value?(kept[:end_date]) || kept[:end_date] == kept[:start_date]
          longer = single_date && other[:end_date].to_s > other[:start_date].to_s
          filled = []
          filled << :start_date if undated && !blank_value?(other[:start_date])
          filled << :end_date if longer && (undated || kept[:start_date] == other[:start_date])
          %i[start_date end_date].each { |field| updates[field] = (filled.include?(field) ? other : kept)[field] }
          filled
        end

        # The mention with the parent's own details in it. An end that came with
        # another start doesn't fit the start that they set.
        def with_edits(mention, saved)
          fields = EditedFields.locked(saved)
          { start_date: :end_date, start_time: :end_time }.each do |start, finish|
            next if !fields.include?(start) || blank_value?(mention[start]) || mention[start] == saved[start]

            fields |= [finish]
          end
          mention.merge(fields.to_h { |field| [field, saved[field]] })
        end

        # An end time only fits its own start time.
        def without_other_end_time(other, kept)
          starts = [other[:start_time], kept[:start_time]].reject { |time| blank_value?(time) }
          starts.uniq.size > 1 ? other.merge(end_time: nil) : other
        end

        def preserve_blank_enrichable_fields!(write_payload, existing_data)
          existing_data = without_other_end_time(existing_data, write_payload)
          changed = false
          ENRICHABLE_FIELDS.each do |field|
            incoming = write_payload[field]
            if field == :action_required
              preserve_action_required!(write_payload, existing_data, incoming)
              changed = true if action_required_changed?(existing_data, incoming)
            elsif blank_value?(incoming)
              write_payload[field] = existing_data[field] if existing_data.key?(field)
            elsif incoming != existing_data[field]
              changed = true unless field == :section_name
            end
          end
          drop_end_before_start!(write_payload)
          changed
        end

        def drop_end_before_start!(updates, combined = updates)
          same_day = blank_value?(combined[:end_date]) || combined[:end_date] == combined[:start_date]
          times = combined.values_at(:start_time, :end_time)
          updates[:end_time] = nil if ValidationConstants.clamp_end_time(*times, same_day: same_day).nil?
        end

        # For an event that was merged into this one before the chosen details were
        # remembered. Any of them may have been chosen, so its mentions only add what
        # this one doesn't say yet.
        def fill_blanks(mention, existing_data, now)
          mention = mention.merge(year_groups: existing_data[:year_groups]) if Array(mention[:year_groups]).empty?
          build_merge_target_updates(mention, existing_data, now)
        end

        def preserve_action_required!(write_payload, existing_data, incoming)
          existing = existing_data[:action_required]
          if Normalizer.action_required_present?(incoming)
            write_payload[:action_required] = existing if incoming == true &&
                                                          Normalizer.text_action_required?(existing)
            return
          end

          return unless existing_data.key?(:action_required) && Normalizer.action_required_present?(existing)

          write_payload[:action_required] = existing
        end

        def action_required_changed?(existing_data, incoming)
          return false unless Normalizer.action_required_present?(incoming)

          existing = existing_data[:action_required]
          return false if incoming == true && Normalizer.text_action_required?(existing)
          return true if existing == true && incoming.is_a?(String)

          incoming != existing
        end

        def build_merge_target_updates(source_data, target_data, now)
          updates = { updated_at: now }
          source_data = with_edits(source_data, target_data)
          changed = enrich_target_fields!(updates, source_data, target_data)
          changed = true if apply_merge_context!(updates, target_data, source_data)
          updates[:year_groups] = YearGroups.combine_mentions(target_data[:year_groups], source_data[:year_groups])
          changed = true if updates[:year_groups] != Array(target_data[:year_groups])
          updates[:detail_dates] = DetailDates.combine(target_data.merge(updates), source_data, target_data)
          if changed && in_calendar?(target_data)
            updates[:details_updated] = true
          elsif changed && source_data[:needs_review]
            updates[:needs_review] = true
          end
          updates
        end

        def enrich_target_fields!(updates, source_data, target_data)
          changed = fill_dates!(updates, target_data, source_data).any?
          source_data = without_other_end_time(source_data, target_data)
          # Wording would turn a to-do back on that a parent unticked.
          source_data = source_data.merge(own_action: nil) if unticked?(target_data)
          ENRICHABLE_FIELDS.each do |field|
            source_val = source_data[field]
            if field == :action_required
              next if Normalizer.text_action_required?(target_data[field]) ||
                      !action_required_changed?(target_data, source_val)
            elsif !blank_value?(target_data[field]) || blank_value?(source_val)
              next
            end

            updates[field] = source_val
            changed = true unless field == :section_name
          end
          drop_end_before_start!(updates, target_data.merge(updates))
          changed
        end

        def unticked?(data)
          EditedFields.locked(data).include?(:action_required)
        end

        def apply_merge_context!(updates, primary_data, secondary_data)
          all_day_cleared = false
          if primary_data[:all_day] == true && !blank_value?(secondary_data[:start_time]) &&
             !Array(primary_data[:edited_fields]).include?("all_day")
            updates[:all_day] = false
            all_day_cleared = true
          end
          best_quote = preferred_source_quote(primary_data[:source_quote], secondary_data[:source_quote])
          updates[:source_quote] = best_quote if best_quote && !best_quote.to_s.strip.empty?
          mentions = collect_mentions(primary_data, secondary_data)
          updates[:mentions] = mentions unless mentions.empty?
          # BL-027: union source-newsletter provenance (primary first via
          # the primary datum). Deliberately does not flip the returned
          # changed flag: a repeat mention from a new newsletter alone
          # must not mark details_updated.
          shas = collect_newsletter_sha256s(primary_data, secondary_data)
          updates[:newsletter_sha256s] = shas unless shas.empty?
          all_day_cleared
        end

        def collect_mentions(*sources, max_mentions: Normalizer::MAX_MENTIONS)
          combined = []
          sources.each do |source|
            combined.concat(Array(source[:mentions]))
            quote = source[:source_quote].to_s.strip
            next if quote.empty?

            combined << {
              quote: quote,
              section_name: source[:section_name],
              newsletter_sha256: source[:newsletter_sha256]
            }
          end
          Normalizer.normalize_mentions(combined, max_mentions: max_mentions)
        end

        def collect_newsletter_sha256s(primary_data, secondary_data)
          NewsletterProvenance.shas(
            primary_data[:newsletter_sha256] || primary_data["newsletter_sha256"],
            [
              *Array(primary_data[:newsletter_sha256s] || primary_data["newsletter_sha256s"]),
              secondary_data[:newsletter_sha256] || secondary_data["newsletter_sha256"],
              *Array(secondary_data[:newsletter_sha256s] || secondary_data["newsletter_sha256s"])
            ],
            Array(primary_data[:mentions]) + Array(secondary_data[:mentions])
          )
        end

        def preferred_source_quote(primary_quote, secondary_quote)
          primary = primary_quote.to_s.strip
          secondary = secondary_quote.to_s.strip
          return primary_quote if secondary.empty?
          return secondary_quote if primary.empty?

          secondary.length > primary.length ? secondary_quote : primary_quote
        end
      end
    end
  end
end
