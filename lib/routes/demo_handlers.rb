# frozen_string_literal: true

require_relative "../app_helpers"
require_relative "../item_counts"
require_relative "../no_school"
require_relative "../to_dos"
require_relative "../view_helpers"
require_relative "../week_handout"
require_relative "../week_plan"
require_relative "demo/page_state"
require_relative "demo/sample_data"
require_relative "route_params"
require_relative "route_responses"
require_relative "routine_form"

module SchoolBell
  module DemoHandlers
    include DemoSampleData
    include DemoPageState
    include RouteParams
    include RouteResponses
    include RoutineForm
    include ViewHelpers

    DEMO_ADDED = { status: "approved", sync_status: ADDED }.freeze
    DEMO_STATUS_UPDATES = {
      "skip" => { status: "skipped" }.freeze,
      "to_do_done" => { to_do_done_at: DemoPageState::TICKED }.freeze,
      "to_do_undo" => { to_do_done_at: nil }.freeze,
      "there_is_school" => { no_school: false }.freeze
    }.freeze

    DEMO_ROUTINE_UPDATES = {
      "sync" => { status: "synced", sync_status: ADDED }.freeze,
      "skip" => { status: "skipped" }.freeze
    }.freeze

    private

    def handle_demo_routes(req)
      @demo_mode = true
      @children = DEMO_CHILDREN
      @newsletters_by_sha = demo_newsletters_by_sha
      req.is { req.get { @notices = sort_notices_by_date(load_demo_events) and view("demo") } }
      req.get("week") { render_demo_week(req) }
      req.on("notices") { handle_demo_notices(req) }
      req.on("routines") { handle_demo_routines(req) }
      req.on("newsletters") { handle_demo_newsletters(req) }
    end

    # The same week whatever the date is, so it never runs out of samples (BL-036).
    # Mark done only opens this page again, with the event's ID in the address.
    def render_demo_week(req)
      events = load_demo_events.map do |event|
        event[:id] == req.params["done"] ? event.merge(DEMO_STATUS_UPDATES["to_do_done"]) : event
      end
      @ticked = events.find { |event| ToDos.state(event, today: DEMO_TODAY) == :done }
      family = { year_groups: DEMO_CHILDREN.map { |child| child[:year_group] }, today: DEMO_TODAY }
      rule = demo_no_school_rule(events)
      @week = WeekPlan.new(events: events, routines: load_demo_routines,
                           days_off: DaysOff.new(rule: rule, events: events, **family), **family)
      view("demo_week")
    end

    def handle_demo_newsletters(req)
      req.is { req.get { render_demo_newsletters(req) } }
      req.post("fetch") do
        check_csrf!
        req.redirect "/demo/newsletters?demo_action=1"
      end
      req.on String do |id|
        check_csrf!
        req.halt 404, "Demo newsletter not found" unless DEMO_NEWSLETTERS.any? { |nl| nl[:sha256] == id }

        req.post("rescan") { req.redirect "/demo/newsletters?demo_action=1" }
        req.post("retry") { req.redirect "/demo/newsletters?demo_action=1" }
      end
    end

    def render_demo_newsletters(req)
      @show_demo_action = req.params["demo_action"] == "1"
      assign_newsletters_state(DEMO_NEWSLETTERS, load_demo_events, load_demo_routines, demo_mode: true)
      view("demo_newsletters")
    end

    def handle_demo_notices(req)
      check_csrf!
      req.post "skip_remaining" do
        skipped = sort_notices_by_date(demo_events(req)).map do |ev|
          ev[:status] == "pending" && !ItemCounts.notice_past?(ev) ? ev.merge(status: "skipped") : ev
        end
        render_notice_list_htmx(notices: skipped, demo_mode: true, children: DEMO_CHILDREN,
                                newsletters_by_sha: demo_newsletters_by_sha)
      end
      req.on String do |id|
        notice = demo_events(req).find { |ev| ev[:id] == id }
        req.halt 404, "Demo notice not found" unless notice
        handle_demo_notice_post(req, notice)
      end
    end

    def handle_demo_routines(req)
      req.is do
        req.get do
          @show_demo_action = req.params["demo_action"] == "1"
          @routines = sort_routines_by_term(load_demo_routines)
          view("demo_routines")
        end
        req.post do
          check_csrf!
          req.redirect "/demo/routines?demo_action=1"
        end
      end
      req.on String do |id|
        check_csrf!
        routine = demo_routines(req).find { |rt| rt[:id] == id }
        req.halt 404, "Demo routine not found" unless routine
        handle_demo_routine_post(req, routine)
      end
    end

    def handle_demo_routine_post(req, routine)
      DEMO_ROUTINE_UPDATES.each { |action, updates| req.post(action) { render_demo_routine(routine.merge(updates)) } }
      req.post("restore") { render_demo_routine(undone(routine, added: "synced")) }
      req.post("week") { render_demo_routine(routine.merge(week_chosen(req, routine) || {})) }
      req.post("edit") { render_demo_routine(routine.merge(routine_edits(req, routine).transform_keys(&:to_sym))) }
      req.post("delete") { htmx_request? ? "" : req.redirect("/demo/routines") }
    end

    def handle_demo_notice_post(req, notice)
      req.post("approve") { add_demo_notice(notice) }
      DEMO_STATUS_UPDATES.each { |action, updates| req.post(action) { render_demo_notice(notice.merge(updates)) } }
      req.post("restore") { render_demo_notice(undone(notice, added: "approved")) }
      req.post("use_idea") do
        render_demo_notice(PrepDetails.idea(notice) ? notice.merge(prep_idea_used: true) : notice)
      end
      req.post "edit" do
        attrs = sanitize_notice_params(req.params)
        ensure_title!(req, attrs)
        ensure_dates!(req)
        attrs, changed = link_action(attrs, req.params["changed"])
        updates = only_changed(attrs, changed).transform_keys(&:to_sym)
        render_demo_notice(notice.merge(PrepDetails.parent_change(notice, updates)))
      end
    end

    def add_demo_notice(notice)
      return refuse_undated_demo_notice(notice) if notice[:start_date].to_s.empty?

      render_demo_notice(notice.merge(DEMO_ADDED, no_school: NoSchool.answer_once_added(notice)))
    end

    # Google Calendar can't take an event without a date either (EventBuilder).
    def refuse_undated_demo_notice(notice)
      response.status = 422
      render_demo_notice(notice.merge(sync_error: "This event has no date. Edit it to add one first."))
    end

    def render_demo_notice(notice)
      render("_notice_card", locals: { notice: with_review_flag(notice), demo_mode: true, children: DEMO_CHILDREN,
                                       newsletters_by_sha: demo_newsletters_by_sha })
    end

    def render_demo_routine(routine)
      render("_routine_card", locals: { routine: with_review_flag(routine), demo_mode: true, children: DEMO_CHILDREN,
                                        newsletters_by_sha: demo_newsletters_by_sha,
                                        fortnight: demo_fortnight_choice(routine) })
    end

    # The same rule and day as the demo of This week, so the two pages agree.
    def demo_fortnight_choice(routine)
      return unless RoutineDays.new(routine).fortnightly?

      FortnightChoice.new(routine, demo_no_school_rule(load_demo_events), today: DEMO_TODAY)
    end

    def demo_no_school_rule(events) = NoSchool.new(events: events, dates: [], children: DEMO_CHILDREN)
  end
end
