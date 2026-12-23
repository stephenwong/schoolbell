# frozen_string_literal: true

require_relative "../hash_helpers"
require_relative "normalizer"

module SchoolBell
  module Store
    module Notice
      module MergePolicy # rubocop:disable Metrics/ModuleLength
        extend HashHelpers

        ENRICHABLE_FIELDS = %i[start_time end_time location action_required deadline section_name].freeze

        module_function

        def merge_existing_notice_fields!(write_payload, existing_data)
          changed = preserve_canonical_fields!(write_payload, existing_data)
          changed = true if preserve_blank_enrichable_fields!(write_payload, existing_data)
          changed = true if apply_merge_context!(write_payload, existing_data, write_payload)
          return unless (existing_data[:status] == "approved" && changed) ||
                        existing_data[:details_updated] == true

          write_payload[:details_updated] = true
        end

        def preserve_canonical_fields!(write_payload, existing_data)
          changed = false
          %i[title start_date end_date].each do |field|
            if !blank_value?(existing_data[field])
              write_payload[field] = existing_data[field]
            elsif !blank_value?(write_payload[field])
              changed = true
            end
          end
          existing_years = Array(existing_data[:year_groups])
          incoming_years = Array(write_payload[:year_groups])
          merged_years = union_year_groups(existing_years, incoming_years)
          write_payload[:year_groups] = merged_years
          changed = true if merged_years != existing_years
          changed
        end

        def preserve_blank_enrichable_fields!(write_payload, existing_data)
          changed = false
          ENRICHABLE_FIELDS.each do |field|
            incoming = write_payload[field]
            if field == :action_required
              preserve_action_required!(write_payload, existing_data, incoming)
              changed = true if action_required_changed?(existing_data, incoming)
            elsif blank_value?(incoming)
              write_payload[field] = existing_data[field] if existing_data.key?(field)
            elsif incoming != existing_data[field]
              changed = true
            end
          end
          changed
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

        def union_year_groups(first, second)
          (Array(first) + Array(second)).uniq
        end

        def build_merge_target_updates(source_data, target_data, now)
          updates = { updated_at: now }
          changed = enrich_target_fields!(updates, source_data, target_data)
          changed = true if apply_merge_context!(updates, target_data, source_data)
          updates[:year_groups] = union_year_groups(target_data[:year_groups], source_data[:year_groups])
          changed = true if updates[:year_groups] != Array(target_data[:year_groups])
          updates[:details_updated] = true if target_data[:status] == "approved" && changed
          updates
        end

        def enrich_target_fields!(updates, source_data, target_data)
          changed = false
          ENRICHABLE_FIELDS.each do |field|
            source_val = source_data[field]
            if field == :action_required
              next unless !Normalizer.action_required_present?(target_data[field]) &&
                          Normalizer.action_required_present?(source_val)
            elsif !blank_value?(target_data[field]) || blank_value?(source_val)
              next
            end

            updates[field] = source_val
            changed = true
          end
          changed
        end

        def apply_merge_context!(updates, primary_data, secondary_data)
          all_day_cleared = false
          if primary_data[:all_day] == true && !blank_value?(secondary_data[:start_time])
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
          Normalizer.normalize_newsletter_sha256s(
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
