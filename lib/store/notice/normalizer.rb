# frozen_string_literal: true

require_relative "../../newsletter_provenance"
require_relative "../../validation_constants"
require_relative "../hash_helpers"

module SchoolBell
  module Store
    module Notice
      module Normalizer
        extend HashHelpers

        MAX_MENTIONS = ValidationConstants::MAX_MENTIONS
        TO_DO_FIELDS = %i[to_do_done_at own_action reminder_event_id reminder_date reminder_text].freeze

        module_function

        def normalize(id, raw)
          data = symbolize_keys(raw)
          mentions = normalize_mentions(data[:mentions])
          {
            fingerprint: id, title: data[:title], start_date: data[:start_date], end_date: data[:end_date],
            start_time: data[:start_time], end_time: data[:end_time],
            all_day: data.fetch(:all_day, false) == true, year_groups: Array(data[:year_groups]),
            location: data[:location], action_required: normalize_action_required(data.fetch(:action_required, false)),
            deadline: data[:deadline], status: data[:status] || "pending", cal_event_id: data[:cal_event_id],
            newsletter_sha256: data[:newsletter_sha256],
            newsletter_sha256s: NewsletterProvenance.shas(data[:newsletter_sha256],
                                                          data[:newsletter_sha256s], mentions),
            sync_status: data[:sync_status] || "unsynced",
            confidence: data[:confidence], source_quote: data[:source_quote], section_name: data[:section_name],
            mentions: mentions,
            needs_review: data[:needs_review], details_updated: data[:details_updated] == true
          }.merge(normalize_metadata(data))
        end

        def normalize_metadata(data)
          {
            prep_notes: data[:prep_notes], prep_idea: data[:prep_idea], prep_idea_used: data[:prep_idea_used] == true,
            possible_duplicate_of: data[:possible_duplicate_of],
            possible_duplicate_title: data[:possible_duplicate_title],
            merged_into: data[:merged_into],
            **TO_DO_FIELDS.to_h { |field| [field, data[field]] },
            no_school: data[:no_school],
            category: data[:category],
            likely_routine: data[:likely_routine] == true,
            edited_fields: Array(data[:edited_fields]),
            detail_dates: data[:detail_dates] || {},
            expires_at: data[:expires_at],
            created_at: data[:created_at],
            updated_at: data[:updated_at]
          }
        end

        def normalize_mentions(raw_mentions, max_mentions: MAX_MENTIONS)
          seen = {}
          result = []
          Array(raw_mentions).each do |entry|
            break if result.size >= max_mentions
            next unless entry.is_a?(Hash)

            item = symbolize_keys(entry)
            quote = item[:quote].to_s.strip
            next if quote.empty?

            key = quote.downcase.gsub(/\s+/, " ")
            next if seen[key]

            seen[key] = true
            result << {
              quote: quote,
              section_name: item[:section_name],
              newsletter_sha256: item[:newsletter_sha256]
            }
          end
          result
        end

        def normalize_action_required(value)
          return true if value == true
          return false if value.nil? || value == false
          return false unless value.is_a?(String)

          stripped = value.strip
          stripped.empty? ? false : stripped
        end

        def action_required_present?(value)
          value == true || (value.is_a?(String) && !value.strip.empty?)
        end

        def text_action_required?(value)
          value.is_a?(String) && !value.strip.empty?
        end
      end
    end
  end
end
