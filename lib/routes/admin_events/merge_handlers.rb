# frozen_string_literal: true

require_relative "../route_params"
require_relative "../route_responses"

module SchoolBell
  module AdminEventsMergeHandlers
    include RouteParams
    include RouteResponses

    def handle_notice_merge(req, notice)
      target_fp = notice[:possible_duplicate_of].to_s
      req.halt 422, "No merge target" unless AppHelpers::FINGERPRINT_REGEX.match?(target_fp)

      merged_target = deps[:repo].merge_notice_into(notice[:fingerprint], target_fp)
      target_title = merged_target&.dig(:title) || notice[:possible_duplicate_title] || "existing event"
      return render_notice_list_htmx(merge_message: "Merged duplicate into #{target_title}.") if htmx_request?

      req.redirect "/events"
    rescue Store::NotFoundError => e
      req.halt 404, e.message
    rescue ArgumentError => e
      req.halt 422, e.message
    end

    def handle_merge_batch(req) # rubocop:disable Metrics/AbcSize
      target_fp = req.params["target_fingerprint"].to_s.strip
      req.halt 422, "Invalid merge target" unless AppHelpers::FINGERPRINT_REGEX.match?(target_fp)

      sources = parse_merge_sources(req.params["source_fingerprints"], target_fp)
      req.halt 422, "Select at least one other event to merge" if sources.empty?
      req.halt 422, "Too many events selected (max 10)" if sources.size > 10

      merged_target = deps[:repo].merge_notices_batch(
        sources, target_fp, field_overrides: extract_merge_overrides(req.params)
      )
      target_title = merged_target&.dig(:title) || "existing event"
      msg = "Merged #{sources.size} #{sources.size == 1 ? "event" : "events"} into #{target_title}."
      return render_notice_list_htmx(merge_message: msg) if htmx_request?

      req.redirect "/events"
    rescue Store::NotFoundError => e
      req.halt 404, e.message
    rescue ArgumentError => e
      req.halt 422, e.message
    end

    def parse_merge_sources(raw_sources, target_fp)
      Array(raw_sources).map { |fp| fp.to_s.strip }.grep(AppHelpers::FINGERPRINT_REGEX).uniq.reject { |fp| fp == target_fp }
    end

    def extract_merge_overrides(params)
      override_keys = %w[title start_date end_date start_time end_time all_day location year_groups]
      present = params.slice(*override_keys)
      return {} if present.empty?

      sanitize_notice_params(present).transform_keys(&:to_sym).slice(*present.keys.map(&:to_sym))
    end

    def handle_deduplicate(req)
      result = deps[:notice_deduplicator].run
      query = "dedup_merged=#{result[:merged].to_i}" \
              "&dedup_routines=#{result[:routine_overlaps].to_i}" \
              "&dedup_flagged=#{result[:flagged].to_i}"
      req.redirect "/events?#{query}"
    rescue ArgumentError, Store::NotFoundError => e
      deps[:logger].warn(event: "dedup_sweep_rejected", message: e.message, error_class: e.class.name)
      req.halt 422, e.message
    end

    def parse_dedup_summary(params)
      keys = %w[dedup_merged dedup_routines dedup_flagged]
      return nil unless keys.any? { |k| params.key?(k) }

      merged = bound_dedup_count(params["dedup_merged"])
      routines = bound_dedup_count(params["dedup_routines"])
      flagged = bound_dedup_count(params["dedup_flagged"])
      format_dedup_summary(merged: merged, routines: routines, flagged: flagged)
    end

    def bound_dedup_count(raw)
      raw.to_s.match?(/\A\d{1,4}\z/) ? raw.to_i : 0
    end

    def format_dedup_summary(merged:, routines:, flagged:)
      parts = []
      parts << "Merged #{merged} duplicate #{merged == 1 ? "event" : "events"}" if merged.positive?
      parts << "#{routines} routine #{routines == 1 ? "overlap" : "overlaps"} skipped" if routines.positive?
      parts << "#{flagged} flagged to review" if flagged.positive?
      parts.empty? ? "No duplicate events found." : "#{parts.join(", ")}."
    end
  end
end
