# frozen_string_literal: true

require_relative "../app_helpers"
require_relative "../newsletter_provenance"
require_relative "../view_helpers"
require_relative "guide_responses"
require_relative "request_records"

module SchoolBell
  module RouteResponses
    include ViewHelpers
    include GuideResponses
    include RequestRecords

    private

    def saved_children
      family_settings.children || []
    end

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

    def render_notice_list_htmx(notices: nil, demo_mode: false, children: nil, merge_message: nil,
                                newsletters_by_sha: nil)
      notices ||= sort_notices_by_date(deps[:repo].list_notices)
      children ||= saved_children
      newsletters_by_sha ||= newsletters_after_saving
      render("_notice_list", locals: { notices: notices, demo_mode: demo_mode, merge_message: merge_message,
                                       children: children, newsletters_by_sha: newsletters_by_sha })
    end

    def render_notice_list_or_redirect(req, redirect_to:, merge_message: nil, notices: nil)
      return req.redirect(redirect_to) unless htmx_request?

      "#{render_notice_list_htmx(notices: notices, merge_message: merge_message)}#{guide_update("/events")}"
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

    def respond_notice(req, notice)
      respond_card(req, notice, template: "_notice_card",
                                locals: { notice: notice, demo_mode: false, children: saved_children,
                                          newsletters_by_sha: card_newsletters_by_sha(notice) },
                                redirect_to: "/events")
    end

    def respond_routine(req, routine)
      respond_card(req, routine, template: "_routine_card",
                                 locals: { routine: routine, demo_mode: false, children: saved_children,
                                           newsletters_by_sha: card_newsletters_by_sha(routine) },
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
