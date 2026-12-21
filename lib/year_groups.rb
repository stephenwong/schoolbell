# frozen_string_literal: true

module SchoolBell
  module YearGroups
    PRIMARY_YEAR_GROUPS = ["Kindergarten", "Year 1", "Year 2", "Year 3", "Year 4", "Year 5", "Year 6"].freeze
    WHOLE_SCHOOL_LABELS = ["k-6", "k–6", "all", "whole school", "all years"].freeze
    KINDERGARTEN_ALIASES = %w[k kindy kindergarten].freeze

    module_function

    def collect_year_groups(notices)
      extras = Array(notices).flat_map { |n| Array(n[:year_groups]) }.map { |g| normalize_year_group(g) }
                             .reject { |g| g.empty? || whole_school_label?(g) || PRIMARY_YEAR_GROUPS.include?(g) }
                             .uniq.sort
      PRIMARY_YEAR_GROUPS + extras
    end

    def normalize_year_group(label)
      cleaned = label.to_s.strip.gsub(/\s+/, " ")
      return "Kindergarten" if KINDERGARTEN_ALIASES.include?(cleaned.downcase)

      PRIMARY_YEAR_GROUPS.find { |group| group.casecmp?(cleaned) } || cleaned
    end

    def whole_school_label?(label)
      WHOLE_SCHOOL_LABELS.include?(label.to_s.strip.downcase)
    end

    def notice_year_group_attr(notice)
      groups = Array(notice[:year_groups]).map { |g| normalize_year_group(g) }.reject(&:empty?)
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

      name = (child[:name] || child["name"]).to_s.strip.gsub(/\s+/, " ")
      year = normalize_year_group(child[:year_group] || child["year_group"])
      return nil if name.empty? || year.empty?

      { name: name, year_group: year }
    end

    def matches_selected_year_groups?(groups, selected_groups)
      normalized = Array(groups).map { |g| normalize_year_group(g).downcase }
      return true if normalized.empty?

      selected = Array(selected_groups).map { |g| normalize_year_group(g).downcase }
      normalized.any? { |g| selected.include?(g) || whole_school_label?(g) }
    end
  end
end
