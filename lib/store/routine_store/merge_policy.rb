# frozen_string_literal: true

require "date"
require_relative "../../term_calendar"
require_relative "../../year_groups"
require_relative "../edited_fields"
require_relative "../hash_helpers"

module SchoolBell
  module Store
    class RoutineStore
      # What a newsletter may change on a routine that is already saved.
      module MergePolicy
        include EditedFields
        include HashHelpers

        TERM_FIELDS = %i[effective_label start_date end_date].freeze

        private

        def merge_saved_routine!(write_payload, existing_data, now, keep_days:)
          write_payload[:days_of_week] = existing_data[:days_of_week] if Array(write_payload[:days_of_week]).empty?
          mention = write_payload.dup
          later_term = later_term?(write_payload, existing_data, now)
          if later_term
            start_later_term!(write_payload, existing_data, now)
          else
            keep_term!(write_payload, existing_data, keep_days: keep_days)
          end
          write_payload[:title] = existing_data[:title] unless blank_value?(existing_data[:title])
          write_payload[:year_groups] =
            YearGroups.combine_mentions(existing_data[:year_groups], write_payload[:year_groups])
          keep_edits!(write_payload, existing_data, except: later_term ? TERM_FIELDS : [])
          keep_review_mark!(write_payload, existing_data, mention)
          if rescheduled?(write_payload, existing_data)
            review_again!(write_payload, existing_data)
          elsif existing_data[:status] == "synced"
            # A parent has already looked at these days and dates.
            write_payload[:needs_review] = false
          end
        end

        # Dates that a parent typed stay until they have passed. The newsletter may
        # still name the later term that they corrected.
        def later_term?(write_payload, existing_data, now)
          last_day = last_day_of(existing_data)
          return false if blank_value?(last_day)
          return false if EditedFields.locked(existing_data).intersect?(%i[start_date end_date]) &&
                          last_day >= local_date(now)

          return write_payload[:start_date] > last_day unless blank_value?(write_payload[:start_date])

          # "Until 15 December" gives no start, so its end has to be in a later term.
          write_payload[:end_date].to_s > (TermCalendar.term_end(last_day) || last_day)
        end

        # The family's own date. In the morning, UTC is still on the day before.
        def local_date(now) = now.getlocal.to_date.iso8601

        # Without an end date it belongs to the term it starts in, unless a parent
        # removed the end so that it carries on.
        def last_day_of(routine)
          return routine[:end_date] unless blank_value?(routine[:end_date])

          TermCalendar.term_end(routine[:start_date]) unless EditedFields.locked(routine).include?(:end_date)
        end

        # The label and dates move together, so the old end can't outlive the new start.
        # A last day alone doesn't change the first day of a routine that isn't over.
        def start_later_term!(write_payload, existing_data, now)
          TERM_FIELDS.each { |field| write_payload[field] = nil if blank_value?(write_payload[field]) }
          write_payload[:start_date] ||= existing_data[:start_date] if last_day_of(existing_data) >= local_date(now)
          write_payload[:edited_fields] = Array(existing_data[:edited_fields]) - TERM_FIELDS.map(&:to_s)
        end

        # Fills in what is missing and takes new days, but not from an earlier or later
        # term, or from an older newsletter than the one that gave the saved days.
        def keep_term!(write_payload, existing_data, keep_days:)
          last_day = last_day_of(existing_data)
          other_term = (last_day && write_payload[:start_date].to_s > last_day) ||
                       (!blank_value?(write_payload[:end_date]) &&
                        write_payload[:end_date] < existing_data[:start_date].to_s)
          TERM_FIELDS.each do |field|
            write_payload[field] = existing_data[field] if other_term || !blank_value?(existing_data[field])
          end
          return unless keep_days || other_term || older_newsletter?(write_payload, existing_data)

          write_payload.merge!(existing_data.slice(:days_of_week, :issued_on))
        end

        def older_newsletter?(write_payload, existing_data)
          dates = [write_payload[:issued_on], existing_data[:issued_on]]
          dates.all? && dates.first < dates.last
        end

        def days_changed?(write_payload, existing_data)
          Array(write_payload[:days_of_week]).sort != Array(existing_data[:days_of_week]).sort
        end

        def rescheduled?(sent, existing_data)
          days_changed?(sent, existing_data) ||
            %i[start_date end_date].any? { |field| comparable(sent[field]) != comparable(existing_data[field]) }
        end

        # A day or date that the AI wasn't sure about still needs a look, unless this
        # mention repeats it or a parent typed it.
        def keep_review_mark!(write_payload, existing_data, mention)
          typed = write_payload.slice(*EditedFields.locked(existing_data))
          return unless rescheduled?(mention.merge(typed), write_payload)

          write_payload[:needs_review] ||= existing_data[:needs_review]
        end

        # Google still has the old days or an ended series, so a parent needs to add
        # it again. A skipped routine stays skipped until they bring it back.
        def review_again!(write_payload, existing_data)
          return unless calendar_linked?(existing_data)

          write_payload[:sync_status] = "unsynced"
          write_payload[:status] = "pending" if existing_data[:status] == "synced"
        end
      end
    end
  end
end
