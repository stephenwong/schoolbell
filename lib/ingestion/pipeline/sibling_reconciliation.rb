# frozen_string_literal: true

module SchoolBell
  module Ingestion
    class Pipeline
      module SiblingReconciliation
        private

        # BL-025: after a successful pinned rescan, fold same-source/same-week
        # sibling newsletter documents (orphans minted when the page text
        # changed between scans) into the keeper: re-point their items, then
        # delete the sibling record. Best-effort and idempotent — failures are
        # logged here so they can never flip the ok keeper to failed via the
        # persist rescues above; a re-clicked Rescan converges.
        def reconcile_after_persist(keeper, deadline)
          reconcile_duplicate_siblings(keeper, deadline)
        rescue StandardError => e
          log_reconcile_failed(keeper, e)
        end

        # Best-effort like log_mark_failed_failure: a logger failure here must
        # never propagate into persist_extracted's rescues and flip the ok
        # keeper to failed.
        def log_reconcile_failed(keeper, err)
          @logger&.warn(
            event: "newsletter_duplicate_reconcile_failed",
            keeper_sha256: keeper[:sha256].to_s,
            error_class: err.class.name,
            message: err.message
          )
        rescue StandardError
          nil
        end

        def reconcile_duplicate_siblings(keeper, deadline)
          keeper_sha = keeper[:sha256].to_s
          keeper_url = keeper[:source_url].to_s.strip
          keeper_date = keeper[:newsletter_heading_date]
          return unless keeper[:status].to_s == "ok" && !keeper_sha.empty? && !keeper_url.empty? && keeper_date

          return if skip_reconcile_for_deadline?(keeper_sha, deadline)

          @repo.list_newsletters.each do |sibling|
            next unless duplicate_sibling?(sibling, keeper_sha, keeper_url, keeper_date)
            break if skip_reconcile_for_deadline?(keeper_sha, deadline)

            reconcile_sibling(sibling, keeper_sha)
          end
        end

        # Only printed heading dates count, as in RescanIdentity: two issues
        # scanned in one week from one link aren't copies of each other.
        def duplicate_sibling?(newsletter, keeper_sha, keeper_url, keeper_date)
          return false if newsletter[:sha256].to_s == keeper_sha
          return false unless newsletter[:status].to_s == "ok"
          return false unless newsletter[:source_url].to_s.strip == keeper_url

          same_week?(newsletter[:newsletter_heading_date], keeper_date)
        end

        def reconcile_sibling(sibling, keeper_sha)
          sibling_sha = sibling[:sha256].to_s
          notices_moved = @repo.reassign_notice_newsletter_sha256(from_sha256: sibling_sha, to_sha256: keeper_sha)
          routines_moved = @repo.reassign_routine_newsletter_sha256(from_sha256: sibling_sha, to_sha256: keeper_sha)
          @repo.delete_newsletter(sibling_sha)
          @logger&.info(
            event: "newsletter_duplicate_reconciled",
            message: "Re-pointed duplicate newsletter items to keeper and deleted sibling",
            keeper_sha256: keeper_sha,
            sibling_sha256: sibling_sha,
            notices_moved: notices_moved,
            routines_moved: routines_moved
          )
        end

        # Moving a large duplicate's items takes several seconds, and Firebase
        # Hosting stops waiting for the page after 60.
        def skip_reconcile_for_deadline?(keeper_sha, deadline)
          return false if deadline.nil? || deadline.remaining > SAVE_RESERVE_SECONDS

          @logger&.info(
            event: "newsletter_duplicate_reconcile_skipped",
            message: "Skipped duplicate newsletter reconciliation close to the ingestion deadline",
            keeper_sha256: keeper_sha,
            reason: "deadline_near"
          )
          true
        end
      end
    end
  end
end
