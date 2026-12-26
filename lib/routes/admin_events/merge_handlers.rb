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
      flagged: "dedup_flagged",
      incomplete: "dedup_incomplete"
    }.freeze

    private

    # The page sends the event that its card names, because another scan or
    # clean-up may have found a different duplicate since.
    def handle_notice_merge(req, notice)
      target_fp = safe_utf8(req.params["target_fingerprint"] || notice[:possible_duplicate_of]).strip
      halt_unless_valid_fingerprint!(
        target_fp, status: 422, message: "The other event has been deleted, so there is nothing to merge."
      )

      run_merge_action(req) do
        merged_target = deps[:repo].merge_notice_into(notice[:fingerprint], target_fp)
        target_title = merged_target&.dig(:title) || notice[:possible_duplicate_title] || "existing event"
        "Merged duplicate into #{target_title}."
      rescue Store::ReminderError
        # Not a settled duplicate, so the warning stays.
        raise
      rescue Store::NotFoundError, ArgumentError
        raise unless clear_settled_warning?(notice, target_fp)

        "The other event is no longer separate, so this one was kept."
      end
    end

    # The event that the card names has gone or is already part of this one, so
    # the warning can't be acted on. False when it's too late to clear it: there
    # is a newer warning about another event, or this event has been added.
    def clear_settled_warning?(notice, target_fp)
      return false unless [target_fp, ""].include?(notice[:possible_duplicate_of].to_s)

      !deps[:repo].flag_notice_possible_duplicate_if_pending_unlinked(
        notice[:fingerprint], target_fingerprint: "", target_title: ""
      ).nil?
    end

    def handle_merge_batch(req)
      target_fp = safe_utf8(req.params["target_fingerprint"]).strip
      halt_unless_valid_fingerprint!(target_fp, status: 422, message: "Invalid merge target")

      sources = parse_merge_sources(req.params["source_fingerprints"], target_fp)
      req.halt 422, "Select at least one other event to merge" if sources.empty?
      req.halt 422, "Too many events selected (max 10)" if sources.size > 10
      ensure_dates!(req)

      load_family_settings!
      run_merge_action(req) do
        merged_target = deps[:repo].merge_notices_batch(
          sources, target_fp, field_overrides: extract_merge_overrides(req.params)
        )
        target_title = merged_target&.dig(:title) || "existing event"
        "Merged #{sources.size} #{pluralize(sources.size, "event")} into #{target_title}."
      end
    end

    def parse_merge_sources(raw_sources, target_fp)
      Array(raw_sources).map { |fp| safe_utf8(fp).strip }
                        .grep(AppHelpers::FINGERPRINT_REGEX).uniq.reject { |fp| fp == target_fp }
    end

    def extract_merge_overrides(params)
      override_keys = %w[title start_date end_date start_time end_time all_day location prep_notes year_groups]
      present = params.slice(*override_keys)
      return {} if present.empty?

      overrides = sanitize_notice_params(present).transform_keys(&:to_sym).slice(*present.keys.map(&:to_sym))
      overrides.delete(:title) if overrides[:title].to_s.empty?
      overrides
    end

    def handle_deduplicate(req)
      result = deps[:notice_deduplicator].run(deadline: ingestion_deadline)
      query = DEDUP_QUERY_KEYS.map { |key, param| "#{param}=#{result[key].to_i}" }
      query.unshift("all=1") if req.params["all"] == "1"
      req.redirect "/events?#{query.join("&")}"
    rescue ArgumentError, Store::NotFoundError => e
      deps[:logger].warn(event: "dedup_sweep_rejected", message: e.message, error_class: e.class.name)
      req.halt 422, e.message
    end

    def parse_dedup_summary(params)
      return nil unless DEDUP_QUERY_KEYS.values.any? { |key| params.key?(key) }

      format_dedup_summary(**DEDUP_QUERY_KEYS.transform_values { |param| bound_dedup_count(params[param]) })
    end

    def run_merge_action(req)
      message = yield
      render_notice_list_or_redirect(req, redirect_to: "/events", merge_message: message)
    rescue Store::NotFoundError
      req.halt 404, "One of these events has been deleted. Refresh the page and try again."
    rescue ArgumentError => e
      req.halt 422, e.message
    end

    def pluralize(count, singular, plural = nil)
      count == 1 ? singular : (plural || "#{singular}s")
    end

    def bound_dedup_count(raw)
      count = safe_utf8(raw)
      count.match?(/\A\d{1,4}\z/) ? count.to_i : 0
    end

    def format_dedup_summary(merged:, routine_overlaps:, flagged:, incomplete:)
      parts = []
      parts << "Merged #{merged} duplicate #{pluralize(merged, "event")}" if merged.positive?
      if routine_overlaps.positive?
        parts << "#{routine_overlaps} routine #{pluralize(routine_overlaps, "overlap")} skipped"
      end
      parts << "#{flagged} flagged to review" if flagged.positive?
      parts << "No duplicate events found" if parts.empty? && incomplete.zero?
      sentences = parts.empty? ? [] : ["#{parts.join(", ")}."]
      sentences << "Some events could not be checked. Please try again." if incomplete.positive?
      sentences.join(" ")
    end
  end
end
