# frozen_string_literal: true

require "date"
require_relative "card_search_text"
require_relative "icon_presenter"
require_relative "notice_routine_presenter"

module SchoolBell
  module ViewHelpers
    module NoticeRoutineHelpers
      EVENT_CATEGORY_ICONS = IconPresenter::EVENT_CATEGORY_ICONS
      EVENT_ICON_RULES = IconPresenter::EVENT_ICON_RULES
      DEFAULT_EVENT_ICON = IconPresenter::DEFAULT_EVENT_ICON

      def event_icon_for(notice)
        asset_path(IconPresenter.event_icon_path(notice))
      end

      def date_tile_tone(notice)
        NoticeRoutinePresenter.date_tile_tone(notice)
      end

      def notice_action_required?(notice)
        NoticeRoutinePresenter.notice_action_required?(notice)
      end

      def sort_routines_by_term(routines, today: Date.today)
        NoticeRoutinePresenter.sort_routines_by_term(routines, today: today)
      end

      def routine_card_data_attrs(routine, today: Date.today)
        NoticeRoutinePresenter.routine_card_data_attrs(routine, today: today)
      end

      def notice_past?(notice, today: Date.today)
        NoticeRoutinePresenter.notice_past?(notice, today: today)
      end

      def notice_tab_counts(notices, today: Date.today, default_year_groups: [], show_all: false)
        NoticeRoutinePresenter.notice_tab_counts(
          notices, today: today, default_year_groups: default_year_groups, show_all: show_all
        )
      end

      def routine_tab_counts(routines, default_year_groups: [], show_all: false)
        NoticeRoutinePresenter.routine_tab_counts(
          routines, default_year_groups: default_year_groups, show_all: show_all
        )
      end

      def notice_card_data_attrs(notice)
        NoticeRoutinePresenter.notice_card_data_attrs(notice)
      end

      def event_search_text(notice, children: [], newsletters_by_sha: {})
        CardSearchText.event(notice, children: children, newsletters_by_sha: newsletters_by_sha)
      end

      def routine_search_text(routine, children: [], newsletters_by_sha: {})
        CardSearchText.routine(routine, children: children, newsletters_by_sha: newsletters_by_sha)
      end

      def sort_notices_by_date(notices)
        NoticeRoutinePresenter.sort_notices_by_date(notices)
      end

      def notice_sort_key(notice)
        NoticeRoutinePresenter.notice_sort_key(notice)
      end

      def descending_date_key(iso_date)
        NoticeRoutinePresenter.descending_date_key(iso_date)
      end
    end
  end
end
