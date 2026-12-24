# frozen_string_literal: true

require_relative "../../term_calendar"
require_relative "../heading_date_parser"

module SchoolBell
  module Ingestion
    class Pipeline
      # Decides which newsletter record a rescan updates (ADR-026). Normally it
      # is the clicked row. A school that reuses one link for every issue may
      # now serve a different week there, and saving that over the clicked row
      # would lose the older issue.
      module RescanIdentity
        private

        # The record to update, or nil to save the page as a new newsletter.
        def rescan_target(clicked_sha256, meta, source_url)
          return clicked_sha256 unless clicked_sha256

          clicked = @repo.get_newsletter(clicked_sha256)
          return clicked_sha256 unless clicked && different_issue?(clicked, meta[:heading])

          target = saved_issue_sha256(meta[:heading], source_url)
          log_different_issue(clicked_sha256, target || meta[:sha256])
          target
        end

        # Only printed heading dates count: a missing one says nothing about
        # the issue, and the fallback date is just the day it was scanned.
        def different_issue?(clicked, heading)
          saved_date = TermCalendar.parse_iso_date(clicked[:newsletter_heading_date])
          return false if saved_date.nil? || clicked[:newsletter_heading].to_s.strip == heading.to_s.strip

          # Yearless headings take the latest matching year, so read the page's
          # date as of the saved week as well as today.
          dates = [end_of_week(saved_date), Date.today].filter_map do |reference|
            HeadingDateParser.parse(heading, reference_date: reference)
          end
          dates.any? && dates.none? { |date| same_week?(date, saved_date) }
        end

        def saved_issue_sha256(heading, source_url)
          date = HeadingDateParser.parse(heading, reference_date: Date.today)
          url = source_url.to_s.strip
          return if date.nil? || url.empty?

          @repo.list_newsletters.find do |newsletter|
            newsletter[:status] == "ok" && newsletter[:source_url].to_s.strip == url &&
              same_week?(newsletter[:newsletter_heading_date], date)
          end&.fetch(:sha256)
        end

        # When the page is another issue that is already saved, its own link stays:
        # the clicked link may serve a different issue next week.
        def link_to_save(saved, source_url)
          saved_url = saved&.fetch(:source_url).to_s.strip
          saved_url.empty? ? source_url : saved_url
        end

        # The date printed in the heading. An old issue whose heading prints no
        # year keeps the year it had when first scanned, whenever it is rescanned.
        # The saved year alone won't do: an issue scanned a few days before its
        # printed date used to be saved a year too early, and Rescan corrects that.
        def printed_date(heading, saved)
          saved_date = TermCalendar.parse_iso_date(saved&.fetch(:newsletter_heading_date))
          first_scan = cache_parsed_at(saved&.fetch(:created_at, nil))&.getlocal&.to_date
          as_saved = HeadingDateParser.parse(heading, reference_date: [saved_date, first_scan].compact.max)
          return as_saved if saved_date && as_saved&.end_with?(saved_date.strftime("-%m-%d"))

          HeadingDateParser.parse(heading, reference_date: Date.today)
        end

        def same_week?(left, right)
          left_date, right_date = [left, right].map { |date| TermCalendar.parse_iso_date(date) }
          return false unless left_date && right_date

          TermCalendar.monday_of(left_date) == TermCalendar.monday_of(right_date)
        end

        def end_of_week(date)
          TermCalendar.monday_of(date) + 6
        end

        def log_different_issue(clicked_sha256, saved_sha256)
          @logger&.info(
            event: "newsletter_rescan_different_issue",
            message: "Link now serves a different issue; the clicked newsletter was left unchanged",
            clicked_sha256: clicked_sha256,
            saved_sha256: saved_sha256
          )
        rescue StandardError
          nil
        end
      end
    end
  end
end
