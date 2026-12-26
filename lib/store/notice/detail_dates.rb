# frozen_string_literal: true

require_relative "../hash_helpers"

module SchoolBell
  module Store
    module Notice
      # Remembers the printed date of the newsletter that each detail came from. A
      # later newsletter corrects an earlier one, so scanning the earlier one
      # afterwards must not bring the old detail back.
      module DetailDates
        extend HashHelpers

        FIELDS = %i[end_date start_time end_time location action_required deadline prep_notes].freeze

        module_function

        # `issued_on` is an ISO date, or nil when the newsletter prints none.
        def given_by(mention, issued_on)
          return {} if blank_value?(issued_on)

          FIELDS.select { |field| said?(mention[field]) }
                .to_h { |field| [field, issued_on.to_s] }
        end

        # The event, without an end date that only repeats its start. A single date may
        # be the first of several days.
        def without_same_day_end(event)
          event[:end_date] == event[:start_date] ? event.merge(end_date: nil) : event
        end

        # The mention, without the details that a later newsletter gave.
        def without_outdated(mention, saved)
          outdated = FIELDS.select { |field| date_of(saved, field) > date_of(mention, field, default: "9999") }
          without(mention, saved, outdated)
        end

        # An end time goes with its own start time.
        def without(mention, saved, fields)
          fields |= [:end_time] if fields.include?(:start_time) && mention[:start_time] != saved[:start_time]
          mention.merge(fields.to_h { |field| [field, nil] })
        end

        # Whichever mention a combined detail came from gives its date.
        def combine(combined, mention, saved)
          FIELDS.each_with_object({}) do |field, dates|
            sources = [saved, mention].select do |source|
              !blank_value?(source[field]) && source[field] == combined[field]
            end
            date = sources.map { |source| date_of(source, field) }.max
            dates[field] = date unless blank_value?(date)
          end
        end

        def date_of(record, field, default: "")
          (record[:detail_dates] || {}).fetch(field, default)
        end
      end
    end
  end
end
