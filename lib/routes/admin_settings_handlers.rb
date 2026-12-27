# frozen_string_literal: true

require_relative "../hidden_words"
require_relative "../item_counts"
require_relative "../validation_constants"
require_relative "admin_settings/no_school_handlers"
require_relative "route_params"
require_relative "route_responses"

module SchoolBell
  module AdminSettingsHandlers
    include AdminSettingsNoSchoolHandlers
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
      req.post("hidden_words") { handle_save_hidden_words(req) }
      req.get("hidden_words") { req.redirect "/settings" }
      req.post("no_school_dates") { handle_save_no_school_dates(req) }
      req.get("no_school_dates") { req.redirect "/settings" }
    end

    def handle_save_children(req)
      children = nil
      deps[:repo].save_children do |settings|
        children = children_after_save(req.params, settings.children || [])
        @error = children_error(children)
        children unless @error
      end
      req.redirect "/settings" unless @error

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
    def children_after_save(params, saved)
      submitted = sanitize_children_params(params["children"])
      shown = params.key?("shown") ? sanitize_children_params(params["shown"]) : saved
      return submitted if shown == saved

      changed = submitted - shown
      kept = saved - (shown - submitted)
      # Both parents can enter the same child, so the later save wins. A child in
      # this form as well stays: one name can have two school years.
      replaced = (kept - submitted).select { |child| changed.any? { |other| other[:name].casecmp?(child[:name]) } }
      (kept - replaced) | changed
    end

    def handle_save_hidden_words(req)
      hidden = keep = nil
      saved = deps[:repo].save_hidden_words do |settings|
        hidden = words_after_save(req.params, "hidden_words", settings.hidden_words)
        keep = words_after_save(req.params, "keep_words", settings.keep_words)
        [hidden, keep] if [hidden, keep].all? { |list| list.size <= ValidationConstants::MAX_HIDDEN_WORDS }
      end
      req.redirect "/settings" if saved

      @words_error = "Each list can have up to #{ValidationConstants::MAX_HIDDEN_WORDS} entries. " \
                     "Please remove some and try again."
      assign_settings_state
      @children = saved_children
      @hidden_words = hidden
      @keep_words = keep
      response.status = 422
      view("admin/settings")
    end

    # As for children: what this parent added, respelled and removed is applied
    # to the list as it is now. A respelled entry keeps its place.
    def words_after_save(params, field, saved)
      submitted = typed_words(params[field])
      shown_field = "shown_#{field}"
      shown = params.key?(shown_field) ? typed_words(params[shown_field]) : saved
      removed = word_keys(shown) - word_keys(submitted)
      changed = (submitted - shown).to_h { |entry| [HiddenWords.words(entry), entry] }
      kept = saved.reject { |entry| removed.include?(HiddenWords.words(entry)) }
      respelled = kept.map { |entry| changed.delete(HiddenWords.words(entry)) || entry }
      respelled + changed.values
    end

    def typed_words(value)
      HiddenWords.clean(safe_utf8(value).lines)
    end

    def word_keys(entries)
      entries.map { |entry| HiddenWords.words(entry) }
    end

    def assign_settings_state
      @hidden_words = family_settings.hidden_words
      @keep_words = family_settings.keep_words
      @no_school_dates = family_settings.no_school_dates
      notices = deps[:repo].list_notices
      routines = deps[:repo].list_routines
      @out_of_date_count = out_of_date_count(notices, routines)
      assign_hidden_now(notices, routines)
      @token_record = deps[:oauth].oauth_token_record(sub: current_sub)
      @calendar_id = deps[:config].default_calendar_id
      @timezone = deps[:config].calendar_timezone
    end

    # What the saved words hide, by the same rule as the counts on the pages.
    def assign_hidden_now(notices, routines)
      @hidden_events = []
      @hidden_routines = []
      @any_hidden = false
      return if family_settings.hidden_words.empty?

      events = split_by_words(sort_notices_by_date(notices)).last
      routines = split_by_words(sort_routines_by_term(routines)).last
      @any_hidden = events.any? || routines.any?
      years = family_settings.default_year_groups
      @hidden_events = ItemCounts.countable_hidden_notices(events, default_year_groups: years)
      @hidden_routines = ItemCounts.countable_hidden_routines(routines, default_year_groups: years)
    end

    def distinct_child_count(children)
      children.uniq { |child| [child[:name], child[:year_group]] }.size
    end
  end
end
