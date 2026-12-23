# frozen_string_literal: true

require "date"
require_relative "../item_counts"
require_relative "../store/notice/normalizer"
require_relative "../term_calendar"
require_relative "../year_groups"
require_relative "newsletter_presenter"

module SchoolBell
  module ViewHelpers
    # BL-027 bidirectional linking between newsletters and the events /
    # routines they contained: short source labels on cards, per-newsletter
    # dropdown groupings with status badges, and filter-aware deep links.
    # Pure presenter logic — no I/O; callers pass already-fetched records.
    module NewsletterLinkingPresenter # rubocop:disable Metrics/ModuleLength
      DAY_LABELS = { "MO" => "Mon", "TU" => "Tue", "WE" => "Wed", "TH" => "Thu",
                     "FR" => "Fri" }.freeze
      TERM_LABEL_REGEX = /\ATerm (\d+) · Week (\d+)\z/
      SHORT_LABEL_MAX = 32

      module_function

      # "Term 4 Wk 1 · 12 Oct" for term-time dates, "12 Oct 2026" for other
      # dated issues, else the issue label truncated to 32 chars + "…".
      # The heading-parsed date names the issue; newsletter_date falls back.
      def newsletter_short_label(newsletter)
        date = linking_effective_date(newsletter)
        return truncated_issue_label(newsletter) unless date

        match = TERM_LABEL_REGEX.match(TermCalendar.week_group_for(date.iso8601)[:label].to_s)
        return "Term #{match[1]} Wk #{match[2]} · #{date.strftime("%-d %b")}" if match

        date.strftime("%-d %b %Y")
      end

      # Dates of a card's source newsletters in full, for search (BL-004).
      # Unknown and undated newsletters are skipped.
      def newsletter_search_dates(record, newsletters_by_sha)
        record_newsletter_shas(record).filter_map do |sha|
          newsletter = newsletter_for_sha(newsletters_by_sha, sha)
          linking_effective_date(newsletter)&.strftime("%-d %B %Y") if newsletter
        end
      end

      # { sha256 => { events: [...], routines: [...] } } placing every item
      # under each of its newsletter_sha256s (primary fallback), merged
      # notices excluded, each bucket sorted ascending by date (undated last).
      def group_newsletter_items(notices, routines, today: Date.today, default_year_groups: [], demo_mode: false)
        groups = {}
        opts = { today: today, default_year_groups: default_year_groups, demo_mode: demo_mode }
        Array(notices).each do |notice|
          add_grouped_item(groups, notice, :events, opts)
        end
        Array(routines).each do |routine|
          add_grouped_item(groups, routine, :routines, opts)
        end
        groups.each_value { |bucket| sort_bucket!(bucket) }
        groups
      end

      # Exact-status deep link from a newsletter dropdown to the card:
      # /events?tab=past#notice-<fp> (&all=1 for other-year items).
      def newsletter_item_href(record, kind:, today: Date.today, default_year_groups: [], demo_mode: false)
        base = item_base(kind, demo_mode)
        tab = item_tab(record, kind, today)
        query = "?tab=#{tab}"
        query += "&all=1" if other_years?(record, default_year_groups)
        "#{base}#{query}##{kind == :events ? "notice" : "routine"}-#{record_anchor_id(record)}"
      end

      def newsletter_item_status_badge(record, kind:, today: Date.today)
        status = record_value(record, :status).to_s
        status = "pending" if status.empty?
        return past_event_badge(status) if kind == :events && ItemCounts.notice_past?(record, today: today)

        status_badge(status, record_value(record, :sync_status).to_s)
      end

      # Resolved source links for a card, primary first. SHAs come from the
      # same dual-read as the store normalize: [newsletter_sha256,
      # *newsletter_sha256s, *mentions_shas]. Unknown/expired SHAs are
      # skipped; only the record's own primary SHA is flagged primary.
      def record_newsletter_links(record, newsletters_by_sha, demo_mode: false)
        primary = record_value(record, :newsletter_sha256).to_s
        prefix = demo_mode ? "/demo/newsletters" : "/newsletters"
        record_newsletter_shas(record).filter_map do |sha|
          newsletter = newsletter_for_sha(newsletters_by_sha, sha)
          next unless newsletter

          { sha256: sha, short_label: newsletter_short_label(newsletter),
            full_label: NewsletterPresenter.newsletter_issue_label(newsletter),
            href: "#{prefix}#nl-#{sha}", primary: sha == primary }
        end
      end

      def linking_effective_date(newsletter)
        TermCalendar.parse_iso_date(TermCalendar.value_for(newsletter, :newsletter_heading_date)) ||
          TermCalendar.parse_iso_date(TermCalendar.value_for(newsletter, :newsletter_date))
      end

      def truncated_issue_label(newsletter)
        label = NewsletterPresenter.newsletter_issue_label(newsletter)
        label.length > SHORT_LABEL_MAX ? "#{label[0, SHORT_LABEL_MAX]}…" : label
      end

      def record_value(record, key)
        data = YearGroups.symbolize_keys(record)
        data.is_a?(Hash) ? data[key] : nil
      end

      def record_newsletter_shas(record)
        Store::Notice::Normalizer.normalize_newsletter_sha256s(
          record_value(record, :newsletter_sha256), record_value(record, :newsletter_sha256s),
          record_value(record, :mentions)
        )
      end

      def newsletter_for_sha(newsletters_by_sha, sha)
        return nil unless newsletters_by_sha.respond_to?(:[])

        newsletters_by_sha[sha] || newsletters_by_sha[sha.to_s]
      end

      def other_years?(record, default_year_groups)
        selected = Array(default_year_groups).map { |g| g.to_s.strip }.reject(&:empty?)
        return false if selected.empty?

        !YearGroups.matches_selected_year_groups?(record_value(record, :year_groups), selected)
      end

      def add_grouped_item(groups, record, kind, opts)
        return if kind == :events && record_value(record, :status).to_s == "merged"

        record_newsletter_shas(record).each do |sha|
          bucket = groups[sha] ||= { events: [], routines: [] }
          bucket[kind] << grouped_item(record, kind, sha, opts)
        end
      end

      def grouped_item(record, kind, sha, opts)
        {
          fingerprint: record_value(record, :fingerprint) || record_value(record, :id),
          title: record_value(record, :title).to_s,
          start_date: record_value(record, :start_date), start_time: record_value(record, :start_time),
          date_label: item_date_label(record, kind),
          status_badge: newsletter_item_status_badge(record, kind: kind, today: opts[:today]),
          secondary: sha != record_value(record, :newsletter_sha256).to_s,
          other_years: other_years?(record, opts[:default_year_groups]),
          href: newsletter_item_href(record, kind: kind, today: opts[:today],
                                             default_year_groups: opts[:default_year_groups],
                                             demo_mode: opts[:demo_mode])
        }
      end

      def sort_bucket!(bucket)
        bucket[:events].sort_by! { |item| event_sort_key(item) }
        bucket[:routines].sort_by! { |item| routine_sort_key(item) }
      end

      def event_sort_key(item)
        date = TermCalendar.parse_iso_date(item[:start_date].to_s.empty? ? nil : item[:start_date])
        # Undated items sort by title only (BL-027 §2): start_time must not
        # break the tie-break when there is no date to anchor it.
        [date ? 0 : 1, date ? date.jd : 0, date ? item[:start_time].to_s : "", item[:title].to_s.downcase]
      end

      def routine_sort_key(item)
        date = TermCalendar.parse_iso_date(item[:start_date].to_s.empty? ? nil : item[:start_date])
        [date ? 0 : 1, date ? date.jd : 0, item[:title].to_s.downcase]
      end

      def item_date_label(record, kind)
        date = TermCalendar.parse_iso_date(record_value(record, :start_date))
        kind == :events ? event_date_label(date) : routine_date_label(record, date)
      end

      def event_date_label(date)
        date ? date.strftime("%a %-d %b") : "Date TBC"
      end

      def routine_date_label(record, date)
        days = weekday_summary(record_value(record, :days_of_week))
        return "#{days} · from #{date.strftime("%-d %b")}" if !days.empty? && date
        return "Every #{days}" unless days.empty?
        return "From #{date.strftime("%-d %b")}" if date

        "Weekly"
      end

      def weekday_summary(days)
        Array(days).map { |d| DAY_LABELS[d.to_s.upcase] || d.to_s }.reject(&:empty?).join(", ")
      end

      def item_base(kind, demo_mode)
        return kind == :events ? "/demo" : "/demo/routines" if demo_mode

        kind == :events ? "/events" : "/routines"
      end

      def item_tab(record, kind, today)
        return "past" if kind == :events && ItemCounts.notice_past?(record, today: today)

        status = record_value(record, :status).to_s
        allowed = kind == :events ? %w[approved skipped] : %w[synced skipped]
        allowed.include?(status) ? status : "pending"
      end

      def record_anchor_id(record)
        record_value(record, :fingerprint) || record_value(record, :id)
      end

      def past_event_badge(status)
        label = { "approved" => "Past · Added", "skipped" => "Past · Skipped" }.fetch(status, "Past")
        { label: label, css: "badge-neutral" }
      end

      def status_badge(status, sync_status)
        detached = sync_status == "detached"
        return { label: "Removed from Calendar", css: "badge-review" } if detached && added_status?(status)
        return { label: "Added", css: "badge-added" } if added_status?(status)
        return { label: "Skipped", css: "badge-neutral" } if status == "skipped"

        { label: "To review", css: "badge-review" }
      end

      def added_status?(status)
        %w[approved synced].include?(status)
      end

      class << self
        private :linking_effective_date, :truncated_issue_label, :record_value,
                :record_newsletter_shas, :newsletter_for_sha, :other_years?,
                :add_grouped_item, :grouped_item, :sort_bucket!, :event_sort_key,
                :routine_sort_key, :item_date_label, :event_date_label,
                :routine_date_label, :weekday_summary, :item_base, :item_tab,
                :record_anchor_id, :past_event_badge, :status_badge, :added_status?
      end
    end # rubocop:enable Metrics/ModuleLength
  end
end
