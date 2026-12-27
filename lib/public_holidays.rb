# frozen_string_literal: true

require "date"

module SchoolBell
  # NSW public holidays that fall on a weekday, for the years in the term table.
  # The NSW Government has published 2026 and 2027 (checked 2026-12-27), and later
  # years are calculated from its rules. Check this list with the term dates every
  # January. The August Bank Holiday isn't here, because schools are open.
  module PublicHolidays
    OFFICIAL_UNTIL = 2027

    NAMES = {
      "New Year's Day" => %w[2025-01-01 2026-01-01 2027-01-01 2029-01-01 2030-01-01],
      "New Year's Day holiday" => %w[2028-01-03],
      "Australia Day" => %w[2025-01-27 2026-01-26 2027-01-26 2028-01-26 2029-01-26 2030-01-28],
      "Good Friday" => %w[2025-04-18 2026-04-03 2027-03-26 2028-04-14 2029-03-30 2030-04-19],
      "Easter Monday" => %w[2025-04-21 2026-04-06 2027-03-29 2028-04-17 2029-04-02 2030-04-22],
      "Anzac Day" => %w[2025-04-25 2028-04-25 2029-04-25 2030-04-25],
      "Anzac Day holiday" => %w[2026-04-27 2027-04-26],
      "King's Birthday" => %w[2025-06-09 2026-06-08 2027-06-14 2028-06-12 2029-06-11 2030-06-10],
      "Labour Day" => %w[2025-10-06 2026-10-05 2027-10-04 2028-10-02 2029-10-01 2030-10-07],
      "Christmas Day" => %w[2025-12-25 2026-12-25 2028-12-25 2029-12-25 2030-12-25],
      "Christmas Day holiday" => %w[2027-12-27],
      "Boxing Day" => %w[2025-12-26 2028-12-26 2029-12-26 2030-12-26],
      "Boxing Day holiday" => %w[2026-12-28 2027-12-28]
    }.freeze

    # { date => name }, in date order.
    ALL = NAMES.flat_map { |name, dates| dates.map { |iso| [Date.iso8601(iso), name] } }.sort.to_h.freeze
    private_constant :NAMES, :ALL

    module_function

    def all = ALL

    def name_on(date) = ALL[date]

    # Worked out from the rules, because the government hasn't published it yet.
    def calculated?(date) = date.year > OFFICIAL_UNTIL
  end
end
