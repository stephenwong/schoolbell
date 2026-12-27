# frozen_string_literal: true

require_relative "field_lookup"

module SchoolBell
  module YearGroups
    PRIMARY_YEAR_GROUPS = ["Kindergarten", "Year 1", "Year 2", "Year 3", "Year 4", "Year 5", "Year 6"].freeze
    WHOLE_SCHOOL_LABELS = ["k-6", "all", "whole school", "all years"].freeze
    WHOLE_SCHOOL_SYNONYMS = ["all students", "whole-school"].freeze
    KINDERGARTEN_ALIASES = %w[k kindy kinder kindergarten].freeze
    # However it is spelled: "K – 6", "K to 6", "Kindergarten - Year 6".
    KINDERGARTEN_TO_YEAR_6 = /\A(?:k|kindy|kinder|kindergarten)\s*(?:-|–|—|to)\s*(?:years?|yrs?\.?)?\s*6\z/
    # "Years 3-6", "Yr 3", "K-2", "Stage 2" (NSW stages are two years each).
    YEAR_RANGE = /\A(?:(?<unit>stage|year|yr)s?\.?\s*)?(?<first>k|kindy|kinder|kindergarten|\d{1,2})
                  (?:\s*(?:-|–|—|to)\s*(?:(?<last_unit>stage|year|yr)s?\.?\s*)?(?<last>\d{1,2}))?\z/x
    # Between ranges: "Yr 3/4", "Years 3, 4 and 5".
    LIST_SEPARATOR = %r{\s*(?:,\s*(?:and\b|&)?|\band\b|[/&])\s*}

    EVERYONE = ["Everyone"].freeze

    module_function

    def collect_year_groups(notices)
      raw = Array(notices).flat_map do |record|
        Array(record.is_a?(Hash) ? symbolize_keys(record)[:year_groups] : nil)
      end
      extras = raw.map { |g| normalize_year_group(g) }
                  .reject { |g| g.empty? || whole_school_label?(g) || PRIMARY_YEAR_GROUPS.include?(g) }
                  .uniq.sort
      PRIMARY_YEAR_GROUPS + extras
    end

    def normalize_year_group(label)
      cleaned = label.to_s.strip.gsub(/\s+/, " ")
      return "Kindergarten" if KINDERGARTEN_ALIASES.include?(cleaned.downcase)
      return "K-6" if whole_school_label?(cleaned)

      year_match = /\Ayr\.?\s*(\d{1,2})\z/i.match(cleaned) || /\Ayear\s*(\d{1,2})\z/i.match(cleaned)
      return "Year #{year_match[1].to_i}" if year_match

      PRIMARY_YEAR_GROUPS.find { |group| group.casecmp?(cleaned) } || cleaned
    end

    # Every year a label names. Use this to compare labels, not to change them.
    def years_in(label)
      one_year = PRIMARY_YEAR_GROUPS.find { |group| group.casecmp?(label.to_s) }
      return [one_year] if one_year

      normalized = normalize_year_group(label)
      return [normalized] if whole_school_label?(normalized)

      # "Early Stage 1" is the NSW name for Kindergarten.
      parts = normalized.downcase.gsub("early stage 1", "kindergarten").split(LIST_SEPARATOR)
      ranges = parts.map { |part| YEAR_RANGE.match(part) }
      return [normalized] unless ranges.any? && ranges.all?

      # A number without a unit takes the one before it: "Stage 2 and Years 5/6".
      unit = nil
      numbers = ranges.flat_map do |range|
        unit = range[:unit] || unit
        year_numbers(range, unit: unit)
      end
      numbers.uniq.map { |number| number.zero? ? "Kindergarten" : "Year #{number}" }
    end

    def year_numbers(range, unit:)
      ends = years_at(range[:first], unit)
      ends += years_at(range[:last], range[:last_unit] || unit) if range[:last]
      Range.new(*ends.minmax).to_a
    end

    def years_at(value, unit)
      return [0] if value.start_with?("k")

      number = value.to_i
      unit == "stage" ? [(number * 2) - 1, number * 2] : [number]
    end

    # Adds only the years that aren't there yet: "Yr 3" and "Years 3-6" both cover "Year 3".
    def combine(first, second)
      Array(second).reduce(Array(first)) do |labels, label|
        (years_covered([label]) - years_covered(labels)).empty? ? labels : [*labels, label]
      end
    end

    # "K-6" is all seven years, however they are listed.
    def years_covered(labels)
      labels.flat_map { |label| years_in(label) }
            .flat_map { |year| whole_school_label?(year) ? PRIMARY_YEAR_GROUPS : [year] }
    end

    def every_year?(labels) = (PRIMARY_YEAR_GROUPS - years_covered(Array(labels))).empty?

    # An entry with no year groups is for every child, so it never narrows to the
    # years that another mention names. "K-6" already says that, so it stays.
    def combine_mentions(first, second)
      return combine(first, second) unless [first, second].any? { |years| Array(years).empty? }

      every_year?(first) ? Array(first) : []
    end

    def whole_school_label?(label)
      normalized = label.to_s.strip.gsub(/\s+/, " ").downcase
      WHOLE_SCHOOL_LABELS.include?(normalized) || WHOLE_SCHOOL_SYNONYMS.include?(normalized) ||
        KINDERGARTEN_TO_YEAR_6.match?(normalized)
    end

    def notice_year_group_attr(notice)
      record = notice.is_a?(Hash) ? symbolize_keys(notice) : notice
      groups = Array(record[:year_groups]).flat_map { |g| years_in(g) }.reject(&:empty?)
      return "all" if groups.empty? || groups.any? { |g| whole_school_label?(g) }

      groups.uniq.join("|")
    end

    # Children whose year group appears in `year_groups`; empty or whole-school
    # year lists match every child. Returned in settings order with symbol keys.
    def matching_children(children, year_groups)
      kids = Array(children).filter_map { |child| normalize_child(child) }
      return kids if kids.empty?

      groups = Array(year_groups).flat_map { |g| years_in(g) }.reject(&:empty?)
      return kids if groups.empty? || groups.any? { |g| whole_school_label?(g) }

      kids.select { |child| groups.include?(child[:year_group]) }
    end

    # Who an item is for: the children's names, or its years if it is for none of them.
    def who(children, year_groups)
      names = matching_children(children, year_groups).map { |child| child[:name] }
      return EVERYONE if names.size > 1 && names.size == matching_children(children, []).size
      return names if names.any?

      years = FieldLookup.clean_list(year_groups)
      years.empty? ? EVERYONE : years
    end

    def normalize_child(child)
      return nil unless child.is_a?(Hash)

      record = symbolize_keys(child)
      name = record[:name].to_s.strip.gsub(/\s+/, " ")
      year = normalize_year_group(record[:year_group])
      return nil if name.empty? || year.empty?

      { name: name, year_group: year }
    end

    def symbolize_keys(record)
      return record unless record.is_a?(Hash)

      record.transform_keys(&:to_sym)
    rescue NoMethodError, ArgumentError
      record
    end

    def matches_selected_year_groups?(groups, selected_groups)
      normalized = Array(groups).flat_map { |g| years_in(g) }.map(&:downcase)
      return true if normalized.empty?

      selected = Array(selected_groups).map { |g| normalize_year_group(g).downcase }
      normalized.any? { |g| selected.include?(g) || whole_school_label?(g) }
    end
  end
end
