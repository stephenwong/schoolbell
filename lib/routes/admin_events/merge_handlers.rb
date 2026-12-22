# frozen_string_literal: true

require_relative "../../app_helpers"
require_relative "../route_params"
require_relative "../route_responses"

module SchoolBell
  module AdminEventsMergeHandlers
    include RouteParams
    include RouteResponses

    DEDUP_QUERY_KEYS = {
      merged: "dedup_merged",
      routine_overlaps: "dedup_routines",
      flagged: "dedup_flagged"
    }.freeze

    def handle_notice_merge(req, notice)
      target_fp = notice[:possible_duplicate_of].to_s
      req.halt 422, "No merge target" unless AppHelpers::FINGERPRINT_REGEX.match?(target_fp)

      run_merge_action(req) do
        merged_target = deps[:repo].merge_notice_into(notice[:fingerprint], target_fp)
        target_title = merged_target&.dig(:title) || notice[:possible_duplicate_title] || "existing event"
        "Merged duplicate into #{target_title}."
      end
    end

    def handle_merge_batch(req)
      target_fp = req.params["target_fingerprint"].to_s.strip
      req.halt 422, "Invalid merge target" unless AppHelpers::FINGERPRINT_REGEX.match?(target_fp)

      sources = parse_merge_sources(req.params["source_fingerprints"], target_fp)
      req.halt 422, "Select at least one other event to merge" if sources.empty?
      req.halt 422, "Too many events selected (max 10)" if sources.size > 10

      run_merge_action(req) do
        merged_target = deps[:repo].merge_notices_batch(
          sources, target_fp, field_overrides: extract_merge_overrides(req.params)
        )
        target_title = merged_target&.dig(:title) || "existing event"
        "Merged #{sources.size} #{pluralize(sources.size, "event")} into #{target_title}."
      end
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
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) +
                 Ingestion::Pipeline::INGESTION_BUDGET_SECONDS
      result = deps[:notice_deduplicator].run(deadline: deadline)
      query = DEDUP_QUERY_KEYS.map { |key, param| "#{param}=#{result[key].to_i}" }.join("&")
      req.redirect "/events?#{query}"
    rescue ArgumentError, Store::NotFoundError => e
      deps[:logger].warn(event: "dedup_sweep_rejected", message: e.message, error_class: e.class.name)
      req.halt 422, e.message
    end

    def parse_dedup_summary(params)
      return nil unless DEDUP_QUERY_KEYS.values.any? { |key| params.key?(key) }

      counts = DEDUP_QUERY_KEYS.transform_values { |param| bound_dedup_count(params[param]) }
      format_dedup_summary(
        merged: counts[:merged], routines: counts[:routine_overlaps], flagged: counts[:flagged]
      )
    end

    private

    def run_merge_action(req)
      message = yield
      return render_notice_list_htmx(merge_message: message) if htmx_request?

      req.redirect "/events"
    rescue Store::NotFoundError => e
      req.halt 404, e.message
    rescue ArgumentError => e
      req.halt 422, e.message
    end

    def pluralize(count, singular, plural = nil)
      count == 1 ? singular : (plural || "#{singular}s")
    end

    def bound_dedup_count(raw)
      raw.to_s.match?(/\A\d{1,4}\z/) ? raw.to_i : 0
    end

    def format_dedup_summary(merged:, routines:, flagged:)
      parts = []
      parts << "Merged #{merged} duplicate #{pluralize(merged, "event")}" if merged.positive?
      parts << "#{routines} routine #{pluralize(routines, "overlap")} skipped" if routines.positive?
      parts << "#{flagged} flagged to review" if flagged.positive?
      parts.empty? ? "No duplicate events found." : "#{parts.join(", ")}."
    end
  end
end
