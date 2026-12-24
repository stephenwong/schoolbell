# frozen_string_literal: true

require_relative "../validation_constants"
require_relative "route_params"
require_relative "route_responses"

module SchoolBell
  module AdminSettingsHandlers
    include RouteParams
    include RouteResponses

    private

    def handle_admin_settings(req)
      req.is do
        req.get do
          assign_settings_state
          @children = saved_children
          view("admin/settings")
        end
      end
      req.post("guide", "close") { close_guide(req) }
      req.post("children") { handle_save_children(req) }
      # A refused save leaves this in the address bar.
      req.get("children") { req.redirect "/settings" }
    end

    def handle_save_children(req)
      children = children_after_save(req.params)
      @error = children_error(children)
      unless @error
        deps[:repo].save_children(children)
        req.redirect "/settings"
      end

      assign_settings_state
      @children = children
      response.status = 422
      view("admin/settings")
    end

    def children_error(children)
      if distinct_child_count(children) > ValidationConstants::MAX_CHILDREN
        return "You can save up to #{ValidationConstants::MAX_CHILDREN} children. " \
               "Please remove the extra children and try again."
      end

      without_year = children.filter_map { |child| child[:name] if child[:year_group].empty? }
      return if without_year.empty?

      "Choose a school year for #{without_year.join(" and ")}. To remove a child, clear the name."
    end

    # The other parent may have changed the list since the page was opened, so
    # this parent's changes are applied to the list as it is now.
    def children_after_save(params)
      submitted = sanitize_children_params(params["children"])
      shown = params.key?("shown") ? sanitize_children_params(params["shown"]) : saved_children
      return submitted if shown == saved_children

      changed = submitted - shown
      kept = saved_children - (shown - submitted)
      # Both parents can enter the same child, so the later save wins. A child in
      # this form as well stays: one name can have two school years.
      replaced = (kept - submitted).select { |child| changed.any? { |other| other[:name].casecmp?(child[:name]) } }
      (kept - replaced) | changed
    end

    def assign_settings_state
      @token_record = deps[:oauth].oauth_token_record(sub: current_sub)
      @calendar_id = deps[:config].default_calendar_id
      @timezone = deps[:config].calendar_timezone
    end

    def distinct_child_count(children)
      children.uniq { |child| [child[:name], child[:year_group]] }.size
    end
  end
end
