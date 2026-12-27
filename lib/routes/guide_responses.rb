# frozen_string_literal: true

require_relative "../getting_started"
require_relative "request_records"

module SchoolBell
  # Loads, refreshes and closes the Getting started card (BL-034). Each person
  # sees it until they save something to the calendar or close it.
  module GuideResponses
    include RequestRecords

    GUIDE_PAGES = %w[/events /routines /newsletters].freeze

    private

    # The card's state for a page load, or nil once this person has finished.
    # Pass lists the page has already read (`notices:`, `routines:`,
    # `newsletters:`) so they are not read twice.
    def load_guide(page, **loaded)
      return if family_settings.guide_finished?(current_sub)

      guide_state(page, **loaded)
    end

    def guide_state(page, **loaded)
      repo = deps[:repo]
      newsletters = loaded.fetch(:newsletters) { newsletters_by_sha_map.values }
      latest = sort_newsletters(newsletters).find { |newsletter| newsletter[:status] == "ok" }
      notices = loaded.fetch(:notices) { repo.list_notices }
      routines = loaded.fetch(:routines) { repo.list_routines }
      state = GettingStarted.state(
        newsletters: newsletters,
        notices: notices, visible_notices: visible_notices(notices),
        routines: routines, visible_routines: visible_routines(routines),
        default_year_groups: family_settings.default_year_groups
      )
      state.merge(page: page, show_all: showing_all_years?, suggest_children: saved_children.empty?,
                  newsletter_label: latest && newsletter_issue_label(latest))
    end

    # A card refreshed beside an event has no all=1 of its own, so htmx's note of
    # the address in the browser is used.
    def showing_all_years?
      request.params["all"] == "1" || request.env["HTTP_HX_CURRENT_URL"].to_s.match?(/[?&]all=1(?:[&#]|\z)/)
    end

    # Notes whether a calendar action worked and hands its record straight back.
    # The record alone can't say: editing an added event returns the same status.
    def track_calendar_save(record)
      @calendar_saved = !record[:sync_error] && record[:sync_status] != "detached"
      record
    end

    # The refreshed card to send beside an event or routine, or "" when there is
    # nothing to send. The calendar has already changed by now, so a failure here
    # is logged rather than shown as an error for a save that worked.
    def guide_update(page)
      return "" unless htmx_request? || @calendar_saved
      return "" if family_settings.guide_finished?(current_sub)

      deps[:repo].finish_guide(current_sub) if @calendar_saved
      return "" unless htmx_request?

      guide = guide_state(page, **lists_after_saving)
      render("_getting_started", locals: { guide: guide.merge(finished: @calendar_saved), oob: true })
    rescue StandardError => e
      deps[:logger].warn(event: "guide_update_failed", message: e.message, error_class: e.class.name)
      ""
    end

    def close_guide(req)
      deps[:repo].finish_guide(current_sub)
      page = req.params["return_to"]
      page = "/events" unless GUIDE_PAGES.include?(page)
      req.redirect(req.params["all"] == "1" ? "#{page}?all=1" : page)
    end
  end
end
