# frozen_string_literal: true

require_relative "../app_helpers"
require_relative "../term_calendar"
require_relative "../validation_constants"
require_relative "route_params"

module SchoolBell
  module DemoHandlers
    include RouteParams

    DEMO_STATUS_UPDATES = {
      "approve" => { status: "approved", sync_status: "demo_synced" }.freeze,
      "skip" => { status: "skipped" }.freeze,
      "restore" => { status: "pending" }.freeze
    }.freeze

    # Hardcoded sample children so demo cards showcase "For <name>" badges.
    DEMO_CHILDREN = [
      { name: "Mia", year_group: "Year 3" }.freeze,
      { name: "Jack", year_group: "Year 5" }.freeze
    ].freeze

    DEMO_ROUTINE_UPDATES = {
      "sync" => { status: "synced", sync_status: "demo_synced" }.freeze,
      "skip" => { status: "skipped" }.freeze,
      "restore" => { status: "pending", sync_status: "unsynced" }.freeze
    }.freeze

    def self.demo_routines_template
      @demo_routines_template ||= begin
        raw = AppHelpers.sample_json
        Array(raw["routines"]).each_with_index.map do |entry, idx|
          build_demo_routine(entry, idx, raw["newsletter_title"])
        end.freeze
      end
    end

    # Fallback year pinned to 2026 so demo term dates stay deterministic.
    def self.build_demo_routine(entry, idx, newsletter_title)
      term_info = TermCalendar.resolve_term_dates(
        effective_label: entry["effective_label"], newsletter_title: newsletter_title,
        fallback_year: 2026
      ) || {}
      {
        id: "demo-r-#{idx + 1}", fingerprint: "demo-r-#{idx + 1}", title: entry["title"],
        year_groups: Array(entry["year_groups"]).freeze, days_of_week: Array(entry["days_of_week"]).freeze,
        effective_label: entry["effective_label"] || term_info[:effective_label],
        start_date: entry["start_date"] || term_info[:start_date],
        end_date: entry["end_date"] || term_info[:end_date],
        reminder_time: entry["reminder_time"] || ValidationConstants::DEFAULT_REMINDER_TIME,
        section_name: entry["section_name"],
        source_quote: entry["source_quote"], status: "pending", sync_status: "unsynced"
      }.freeze
    end

    private

    def handle_demo_routes(req)
      @demo_mode = true
      @children = DEMO_CHILDREN
      req.is { req.get { @notices = sort_notices_by_date(load_demo_events) and view("demo") } }
      req.on("notices") { handle_demo_notices(req) }
      req.on("routines") { handle_demo_routines(req) }
    end

    def handle_demo_notices(req)
      check_csrf!
      req.post "skip_remaining" do
        skipped = sort_notices_by_date(load_demo_events).map { |ev| ev.merge(status: "skipped") }
        render("_notice_list", locals: { notices: skipped, demo_mode: true, children: DEMO_CHILDREN })
      end
      req.on String do |id|
        notice = load_demo_events.find { |ev| ev[:id] == id }
        req.halt 404, "Demo notice not found" unless notice
        handle_demo_notice_post(req, notice)
      end
    end

    def handle_demo_routines(req)
      req.is do
        req.get { @routines = sort_routines_by_term(load_demo_routines) and view("demo_routines") }
        req.post do
          check_csrf!
          req.redirect "/demo/routines"
        end
      end
      req.on String do |id|
        check_csrf!
        routine = load_demo_routines.find { |rt| rt[:id] == id }
        req.halt 404, "Demo routine not found" unless routine
        handle_demo_routine_post(req, routine)
      end
    end

    def handle_demo_routine_post(req, routine)
      DEMO_ROUTINE_UPDATES.each { |action, updates| req.post(action) { render_demo_routine(routine.merge(updates)) } }
      req.post "edit" do
        render_demo_routine(routine.merge(sanitize_routine_params(req.params).transform_keys(&:to_sym)))
      end
      req.post("delete") { htmx_request? ? "" : req.redirect("/demo/routines") }
    end

    def handle_demo_notice_post(req, notice)
      DEMO_STATUS_UPDATES.each { |action, updates| req.post(action) { render_demo_notice(notice.merge(updates)) } }
      req.post "edit" do
        updated = notice.merge(sanitize_notice_params(req.params).transform_keys(&:to_sym))
        updated[:needs_review] = low_confidence?(updated[:confidence])
        render_demo_notice(updated)
      end
    end

    def render_demo_notice(notice)
      render("_notice_card", locals: { notice: notice, demo_mode: true, children: DEMO_CHILDREN })
    end

    def render_demo_routine(routine)
      render("_routine_card", locals: { routine: routine, demo_mode: true, children: DEMO_CHILDREN })
    end

    def load_demo_routines
      DemoHandlers.demo_routines_template.map do |routine|
        routine.merge(year_groups: routine[:year_groups].dup, days_of_week: routine[:days_of_week].dup)
      end
    end
  end
end
