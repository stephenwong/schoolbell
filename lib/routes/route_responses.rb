# frozen_string_literal: true

require_relative "../app_helpers"
require_relative "../item_counts"
require_relative "../newsletter_provenance"
require_relative "../prep_details"
require_relative "../view_helpers"
require_relative "calendar_prompts"
require_relative "guide_responses"
require_relative "request_records"

module SchoolBell
  module RouteResponses
    include ViewHelpers
    include CalendarPrompts
    include GuideResponses
    include RequestRecords

    private

    def halt_unless_valid_fingerprint!(value, status:, message:)
      request.halt status, message unless AppHelpers::FINGERPRINT_REGEX.match?(value)
    end

    def ensure_title!(req, attrs)
      req.halt 422, "Enter a name" if attrs["title"].empty?
    end

    def assign_newsletters_state(newsletters, notices, routines, default_year_groups: [], demo_mode: false)
      @newsletters = sort_newsletters(newsletters)
      @newsletter_yield = group_newsletter_yield(notices, routines, default_year_groups: default_year_groups)
      @duplicate_weeks = duplicate_newsletter_weeks(@newsletters)
      @newsletter_items = group_newsletter_items(notices, routines,
                                                 default_year_groups: default_year_groups, demo_mode: demo_mode)
    end

    # { sha256 => count } for every newsletter with a hidden item, even one it
    # only mentions or one that isn't counted (BL-043).
    def hidden_by_newsletter(hidden_notices, hidden_routines, default_year_groups)
      linked = group_newsletter_items(hidden_notices.map(&:first), hidden_routines.map(&:first))
      counted = ItemCounts.countable_hidden_notices(hidden_notices, default_year_groups: default_year_groups) +
                ItemCounts.countable_hidden_routines(hidden_routines, default_year_groups: default_year_groups)
      totals = counted.map { |record, _word| record[:newsletter_sha256] }.tally
      linked.keys.to_h { |sha| [sha, totals.fetch(sha, 0)] }
    end

    # `undo` holds the events that Undo in the message brings back, and when they were skipped.
    # rubocop:disable-next Metrics/ParameterLists
    def render_notice_list_htmx(notices: nil, demo_mode: false, children: nil, merge_message: nil,
                                newsletters_by_sha: nil, undo: nil)
      notices ||= sort_notices_by_date(deps[:repo].list_notices)
      # The demo has no saved words, and no one signed in to read them for.
      notices = visible_notices(notices) unless demo_mode
      children ||= saved_children
      newsletters_by_sha ||= newsletters_after_saving
      render("_notice_list", locals: { notices: notices, demo_mode: demo_mode, merge_message: merge_message,
                                       undo: undo, children: children,
                                       newsletters_by_sha: newsletters_by_sha,
                                       hiding: !demo_mode && family_settings.hidden_words.any? })
    end

    # `changed` holds the events that were skipped or brought back, before and after.
    def render_notice_list_or_redirect(req, redirect_to:, changed: [], **list)
      return req.redirect(redirect_to) unless htmx_request?

      "#{render_notice_list_htmx(**list)}#{guide_update("/events")}#{calendar_prompt_update(*changed)}"
    end

    def handle_record_delete(req, record, linked_message:, redirect_to:, not_found_message:)
      req.halt 422, linked_message if calendar_linked?(record)
      yield
      return "" if htmx_request?

      req.redirect redirect_to
    rescue ArgumentError => e
      req.halt 422, e.message
    rescue Store::NotFoundError
      req.halt 404, not_found_message
    end

    def respond_card(req, record, template:, locals:, redirect_to:)
      guide = guide_update(redirect_to)
      return "#{render(template, locals: locals)}#{guide}" if htmx_request?

      return req.redirect "/auth/login?reconsent=1" if record[:sync_reconsent]

      req.redirect redirect_to
    end

    def respond_notice(req, notice, prep_message: nil)
      locals = { notice: notice, demo_mode: false, children: saved_children,
                 newsletters_by_sha: card_newsletters_by_sha(notice),
                 offer_merge: offer_merge?(notice), prep_message: prep_message }
      card = respond_card(req, notice, template: "_notice_card", locals: locals, redirect_to: "/events")
      "#{card}#{calendar_prompt_update(@notice_before, notice)}"
    end

    # BL-043: with words set, a card only offers a merge into an event that can
    # be seen. The change is saved by now, so a failed read just drops the offer.
    def offer_merge?(notice)
      return true unless htmx_request? && family_settings.hidden_words.any?
      return false if notice[:possible_duplicate_of].to_s.empty?

      other = deps[:repo].get_notice(notice[:possible_duplicate_of])
      !other.nil? && other[:status] != "merged" && visible_notices([other]).any?
    rescue StandardError => e
      deps[:logger].warn(event: "card_duplicate_failed", message: e.message, error_class: e.class.name)
      false
    end

    def respond_routine(req, routine)
      respond_card(req, routine, template: "_routine_card",
                                 locals: { routine: routine, demo_mode: false, children: saved_children,
                                           newsletters_by_sha: card_newsletters_by_sha(routine),
                                           calendar_out_of_date: card_out_of_date?(routine),
                                           fortnight: card_fortnight_choice(routine) },
                                 redirect_to: "/routines")
    end

    # BL-027 code review Round 1: only fetch the newsletter map when the
    # card will actually render (HTMX swap) and the record carries SHAs
    # to resolve; redirect responses discard locals and manual records
    # resolve to no links.
    def card_newsletters_by_sha(record)
      return {} unless htmx_request?
      return {} if NewsletterProvenance.for_record(record).empty?

      newsletters_after_saving
    end

    # What the parent did has been saved, so show the cards without their links.
    def newsletters_after_saving
      newsletters_by_sha_map
    rescue StandardError => e
      deps[:logger].warn(event: "card_newsletters_failed", message: e.message, error_class: e.class.name)
      {}
    end
  end
end
