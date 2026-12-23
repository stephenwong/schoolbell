# frozen_string_literal: true

require_relative "../../validation_constants"
require_relative "../route_params"
require_relative "../route_responses"

module SchoolBell
  module AdminEventsSettingsHandlers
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
      req.post "children" do
        children = sanitize_children_params(req.params["children"])
        if distinct_child_count(children) > ValidationConstants::MAX_CHILDREN
          assign_settings_state
          @children = children
          @error = "You can save up to #{ValidationConstants::MAX_CHILDREN} children. " \
                   "Please remove the extra children and try again."
          response.status = 422
          view("admin/settings")
        else
          deps[:repo].save_children(children)
          req.redirect "/settings"
        end
      end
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
