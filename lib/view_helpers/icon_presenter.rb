# frozen_string_literal: true

require_relative "../year_groups"

module SchoolBell
  module ViewHelpers
    module IconPresenter
      EVENT_ICON_PATHS = {
        sport: "/images/icons/sport.svg",
        excursion: "/images/icons/excursion.svg",
        book: "/images/icons/book.svg",
        holiday: "/images/icons/holiday.svg",
        canteen: "/images/icons/canteen.svg",
        celebration: "/images/icons/celebration.svg",
        community: "/images/icons/community.svg",
        general: "/images/icons/general.svg"
      }.freeze
      EVENT_CATEGORY_ICONS = {
        "sport" => EVENT_ICON_PATHS[:sport],
        "excursion" => EVENT_ICON_PATHS[:excursion],
        "book" => EVENT_ICON_PATHS[:book],
        "holiday" => EVENT_ICON_PATHS[:holiday],
        "canteen" => EVENT_ICON_PATHS[:canteen],
        "celebration" => EVENT_ICON_PATHS[:celebration],
        "community" => EVENT_ICON_PATHS[:community],
        "general" => EVENT_ICON_PATHS[:general]
      }.freeze
      EVENT_ICON_RULES = [
        [/sport|athletic|swim|cross\s+country|gala|carnival|soccer|netball|rugby|cricket/i, EVENT_ICON_PATHS[:sport]],
        [/excursion|zoo|camp|museum|bus|field\s+trip|incursion/i, EVENT_ICON_PATHS[:excursion]],
        [/book|library|report|reading|literacy|numeracy|curriculum|stem|science/i, EVENT_ICON_PATHS[:book]],
        [/pupil\s+free|development\s+day|holiday|vacation|oosh|last\s+day|first\s+day/i, EVENT_ICON_PATHS[:holiday]],
        [/canteen|lunch|bbq|sausage|pizza|bakery|breakfast|food|coffee/i, EVENT_ICON_PATHS[:canteen]],
        [/assembly|award|graduation|concert|carol|mass|liturgy|nativity|parade|christmas|easter|presentation/i,
         EVENT_ICON_PATHS[:celebration]],
        [/p&c|p&f|parent|meeting|wellbeing|community|mufti|fundrais|volunteer|harmony|uniform|mercy/i,
         EVENT_ICON_PATHS[:community]]
      ].freeze
      DEFAULT_EVENT_ICON = EVENT_ICON_PATHS[:general]

      module_function

      def event_icon_path(notice)
        record = YearGroups.symbolize_keys(notice)
        cat_icon = EVENT_CATEGORY_ICONS[record[:category].to_s]
        return cat_icon if cat_icon

        haystack = "#{record[:title]} #{record[:section_name]}"
        matched = EVENT_ICON_RULES.find { |pattern, _path| pattern.match?(haystack) }
        matched ? matched[1] : DEFAULT_EVENT_ICON
      end
    end
  end
end
