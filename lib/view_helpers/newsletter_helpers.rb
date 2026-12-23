# frozen_string_literal: true

require_relative "newsletter_presenter"
require_relative "newsletter_linking_presenter"

module SchoolBell
  module ViewHelpers
    module NewsletterHelpers
      EVENT_FOUND_SEGMENTS = NewsletterPresenter::EVENT_FOUND_SEGMENTS
      ROUTINE_FOUND_SEGMENTS = NewsletterPresenter::ROUTINE_FOUND_SEGMENTS

      def newsletter_issue_label(newsletter)
        NewsletterPresenter.newsletter_issue_label(newsletter)
      end

      def newsletter_week_key(newsletter)
        NewsletterPresenter.newsletter_week_key(newsletter)
      end

      def newsletter_tile_data(newsletter, yield_counts)
        NewsletterPresenter.newsletter_tile_data(newsletter, yield_counts)
      end

      def sort_newsletters(newsletters)
        NewsletterPresenter.sort_newsletters(newsletters)
      end

      def duplicate_newsletter_weeks(newsletters)
        NewsletterPresenter.duplicate_newsletter_weeks(newsletters)
      end

      def group_newsletter_yield(notices, routines, today: Date.today, default_year_groups: [])
        NewsletterPresenter.group_newsletter_yield(
          notices, routines, today: today, default_year_groups: default_year_groups
        )
      end

      def newsletter_found_lines(counts)
        NewsletterPresenter.newsletter_found_lines(counts)
      end

      def format_newsletter_timestamp(value)
        NewsletterPresenter.format_newsletter_timestamp(value)
      end

      def newsletter_scanned_date(newsletter)
        NewsletterPresenter.newsletter_scanned_date(newsletter)
      end

      def newsletter_scanned_tooltip(newsletter)
        NewsletterPresenter.newsletter_scanned_tooltip(newsletter)
      end

      def newsletter_source_url(url)
        NewsletterPresenter.newsletter_source_url(url)
      end

      def newsletter_short_label(newsletter)
        NewsletterLinkingPresenter.newsletter_short_label(newsletter)
      end

      def group_newsletter_items(notices, routines, today: Date.today, default_year_groups: [], demo_mode: false)
        NewsletterLinkingPresenter.group_newsletter_items(
          notices, routines, today: today, default_year_groups: default_year_groups, demo_mode: demo_mode
        )
      end

      def newsletter_item_href(record, kind:, today: Date.today, default_year_groups: [], demo_mode: false)
        NewsletterLinkingPresenter.newsletter_item_href(
          record, kind: kind, today: today, default_year_groups: default_year_groups, demo_mode: demo_mode
        )
      end

      def newsletter_item_status_badge(record, kind:, today: Date.today)
        NewsletterLinkingPresenter.newsletter_item_status_badge(record, kind: kind, today: today)
      end

      def record_newsletter_links(record, newsletters_by_sha, demo_mode: false)
        NewsletterLinkingPresenter.record_newsletter_links(record, newsletters_by_sha, demo_mode: demo_mode)
      end
    end
  end
end
