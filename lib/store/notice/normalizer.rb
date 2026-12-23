# frozen_string_literal: true

require_relative "../../validation_constants"
require_relative "../hash_helpers"

module SchoolBell
  module Store
    module Notice
      module Normalizer
        extend HashHelpers

        MAX_MENTIONS = ValidationConstants::MAX_MENTIONS
        # BL-027: separate provenance cap for newsletter_sha256s. Deliberately
        # not ValidationConstants::MAX_MENTIONS (= 5, locked by the dedup
        # parity spec for mention truncation): a weekly routine can be
        # mentioned by far more than five newsletters.
        MAX_NEWSLETTER_SHA256S = 20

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
            newsletter_sha256s: normalize_newsletter_sha256s(data[:newsletter_sha256],
                                                             data[:newsletter_sha256s], mentions),
            sync_status: data[:sync_status] || "unsynced",
            confidence: data[:confidence], source_quote: data[:source_quote], section_name: data[:section_name],
            mentions: mentions,
            needs_review: data[:needs_review], details_updated: data[:details_updated] == true
          }.merge(normalize_metadata(data))
        end

        # Ordered, deduplicated source-newsletter SHAs with the primary SHA
        # first when present. Mention entries may carry string or symbol
        # keys (legacy documents store nested hashes untouched by the
        # top-level symbolize_keys), so both are read.
        def normalize_newsletter_sha256s(primary_sha, raw_shas, mentions = [], max_shas: MAX_NEWSLETTER_SHA256S)
          candidates = [primary_sha, *Array(raw_shas)]
          Array(mentions).each do |entry|
            next unless entry.is_a?(Hash)

            candidates << (entry[:newsletter_sha256] || entry["newsletter_sha256"])
          end
          seen = {}
          result = []
          candidates.each do |sha|
            break if result.size >= max_shas

            value = sha.to_s
            next if value.empty? || seen[value]

            seen[value] = true
            result << value
          end
          result
        end

        def normalize_metadata(data)
          {
            possible_duplicate_of: data[:possible_duplicate_of],
            possible_duplicate_title: data[:possible_duplicate_title],
            merged_into: data[:merged_into],
            category: data[:category],
            likely_routine: data[:likely_routine] == true,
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
