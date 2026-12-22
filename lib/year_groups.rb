# frozen_string_literal: true

module SchoolBell
  module YearGroups
    PRIMARY_YEAR_GROUPS = ["Kindergarten", "Year 1", "Year 2", "Year 3", "Year 4", "Year 5", "Year 6"].freeze
    WHOLE_SCHOOL_LABELS = ["k-6", "k–6", "all", "whole school", "all years"].freeze
    WHOLE_SCHOOL_SYNONYMS = ["all students", "k - 6", "k to 6", "kindergarten to year 6", "whole-school"].freeze
    KINDERGARTEN_ALIASES = %w[k kindy kindergarten].freeze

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

    def whole_school_label?(label)
      normalized = label.to_s.strip.gsub(/\s+/, " ").downcase
      WHOLE_SCHOOL_LABELS.include?(normalized) || WHOLE_SCHOOL_SYNONYMS.include?(normalized)
    end

    def notice_year_group_attr(notice)
      record = notice.is_a?(Hash) ? symbolize_keys(notice) : notice
      groups = Array(record[:year_groups]).map { |g| normalize_year_group(g) }.reject(&:empty?)
      return "all" if groups.empty? || groups.any? { |g| whole_school_label?(g) }

      groups.uniq.join("|")
    end

    # Children whose year group appears in `year_groups`; empty or whole-school
    # year lists match every child. Returned in settings order with symbol keys.
    def matching_children(children, year_groups)
      kids = Array(children).filter_map { |child| normalize_child(child) }
      return kids if kids.empty?

      groups = Array(year_groups).map { |g| normalize_year_group(g) }.reject(&:empty?)
      return kids if groups.empty? || groups.any? { |g| whole_school_label?(g) }

      kids.select { |child| groups.include?(child[:year_group]) }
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
      normalized = Array(groups).map { |g| normalize_year_group(g).downcase }
      return true if normalized.empty?

      selected = Array(selected_groups).map { |g| normalize_year_group(g).downcase }
      normalized.any? { |g| selected.include?(g) || whole_school_label?(g) }
    end
  end
end
