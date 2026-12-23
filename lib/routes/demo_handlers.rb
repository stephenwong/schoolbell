# frozen_string_literal: true

require_relative "../app_helpers"
require_relative "../item_counts"
require_relative "../validation_constants"
require_relative "../view_helpers"
require_relative "demo/sample_data"
require_relative "route_params"
require_relative "route_responses"

module SchoolBell
  module DemoHandlers
    include DemoSampleData
    include RouteParams
    include RouteResponses
    include ViewHelpers

    DEMO_STATUS_UPDATES = {
      "approve" => { status: "approved", sync_status: "demo_synced" }.freeze,
      "skip" => { status: "skipped" }.freeze,
      "restore" => { status: "pending" }.freeze
    }.freeze

    DEMO_ROUTINE_UPDATES = {
      "sync" => { status: "synced", sync_status: "demo_synced" }.freeze,
      "skip" => { status: "skipped" }.freeze,
      "restore" => { status: "pending", sync_status: "unsynced" }.freeze
    }.freeze

    private

    def handle_demo_routes(req)
      @demo_mode = true
      @children = DEMO_CHILDREN
      @newsletters_by_sha = demo_newsletters_by_sha
      req.is { req.get { @notices = sort_notices_by_date(load_demo_events) and view("demo") } }
      req.on("notices") { handle_demo_notices(req) }
      req.on("routines") { handle_demo_routines(req) }
      req.on("newsletters") { handle_demo_newsletters(req) }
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
        skipped = sort_notices_by_date(load_demo_events).map do |ev|
          ev[:status] == "pending" && !ItemCounts.notice_past?(ev) ? ev.merge(status: "skipped") : ev
        end
        render_notice_list_htmx(notices: skipped, demo_mode: true, children: DEMO_CHILDREN,
                                newsletters_by_sha: demo_newsletters_by_sha)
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
      render("_notice_card", locals: { notice: notice, demo_mode: true, children: DEMO_CHILDREN,
                                       newsletters_by_sha: demo_newsletters_by_sha })
    end

    def render_demo_routine(routine)
      render("_routine_card", locals: { routine: routine, demo_mode: true, children: DEMO_CHILDREN,
                                        newsletters_by_sha: demo_newsletters_by_sha })
    end

    def low_confidence?(confidence)
      confidence.to_f < ValidationConstants::REVIEW_THRESHOLD
    end
  end
end
