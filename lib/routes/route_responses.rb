# frozen_string_literal: true

require_relative "../view_helpers"

module SchoolBell
  module RouteResponses
    include ViewHelpers

    private

    def render_notice_list_htmx(merge_message: nil)
      notices = sort_notices_by_date(deps[:repo].list_notices)
      render("_notice_list", locals: { notices: notices, demo_mode: false, merge_message: merge_message,
                                       children: deps[:repo].get_children || [] })
    end

    def respond_card(req, record, template:, locals:, redirect_to:)
      return render(template, locals: locals) if htmx_request?
      return req.redirect "/auth/login?reconsent=1" if record[:sync_reconsent]

      req.redirect redirect_to
    end

    def respond_notice(req, notice)
      respond_card(req, notice, template: "_notice_card",
                                locals: { notice: notice, demo_mode: false,
                                          children: deps[:repo].get_children || [] },
                                redirect_to: "/events")
    end

    def respond_routine(req, routine)
      respond_card(req, routine, template: "_routine_card",
                                 locals: { routine: routine, children: deps[:repo].get_children || [] },
                                 redirect_to: "/routines")
    end
  end
end
