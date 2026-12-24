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
      # Only the words that also turn up inside unrelated ones are held to a
      # whole word: "Zoom", "Campus", "bookings", "Eastern" and "transport" are
      # not zoo, camp, book, Easter and sport. "Grandparents" is still a parent.
      EVENT_ICON_RULES = [
        [/(?<!tran|pas)sport|athletic|swim|cross\s+country|\bgalas?\b|carnival|soccer|netball|rugby|cricket/i,
         EVENT_ICON_PATHS[:sport]],
        [/excursion|\bzoos?\b|\bcamp(?:s|ing|outs?|fires?|ers?)?\b|museum|\b(?:mini)?bus(?:es)?\b|field\s+trip|
          incursion/ix,
         EVENT_ICON_PATHS[:excursion]],
        [/(?<!face)book(?!ing)|library|report|\breading|literacy|numeracy|curriculum|\bstem\b|science/i,
         EVENT_ICON_PATHS[:book]],
        [/pupil[\s-]+free|development\s+day|holiday|vacation|\boosh\b|last\s+day|first\s+day/i,
         EVENT_ICON_PATHS[:holiday]],
        [/canteen|lunch|bbq|sausage|pizza|bakery|breakfast|food|coffee/i, EVENT_ICON_PATHS[:canteen]],
        [/assembl(?:y|ies)|award|graduation|concert|\bcarol(?:s|l?ing)?\b|\bmass(?:es)?\b|liturgy|nativity|parade|
          christmas|\beaster(?!n)|presentation/ix,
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
