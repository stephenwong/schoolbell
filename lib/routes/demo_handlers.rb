# frozen_string_literal: true

module SchoolBell
  module DemoHandlers
    DEMO_STATUS_UPDATES = {
      "approve" => { status: "approved", sync_status: "demo_synced" }.freeze,
      "skip" => { status: "skipped" }.freeze,
      "restore" => { status: "pending" }.freeze
    }.freeze

    private

    def handle_demo_routes(req)
      @demo_mode = true
      req.is { req.get { @notices = sort_notices_by_date(load_demo_events) and view("demo") } }

      req.on "notices" do
        check_csrf!
        req.post "skip_remaining" do
          skipped = sort_notices_by_date(load_demo_events).map { |ev| ev.merge(status: "skipped") }
          render("_notice_list", locals: { notices: skipped, demo_mode: true })
        end
        req.on String do |id|
          notice = load_demo_events.find { |ev| ev[:id] == id }
          req.halt 404, "Demo notice not found" unless notice
          handle_demo_notice_post(req, notice)
        end
      end
    end

    def handle_demo_notice_post(req, notice)
      DEMO_STATUS_UPDATES.each do |action, updates|
        req.post(action) { render_demo_notice(notice.merge(updates)) }
      end
      req.post "edit" do
        updated = notice.merge(sanitize_notice_params(req.params).transform_keys(&:to_sym))
        updated[:needs_review] = low_confidence?(updated[:confidence])
        render_demo_notice(updated)
      end
    end

    def render_demo_notice(notice)
      render("_notice_card", locals: { notice: notice, demo_mode: true })
    end
  end
end
