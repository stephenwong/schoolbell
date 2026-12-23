# frozen_string_literal: true

require_relative "year_groups"

module SchoolBell
  # Which newsletters an event or routine came from (BL-027).
  module NewsletterProvenance
    # Deliberately not ValidationConstants::MAX_MENTIONS (= 5, locked by the
    # dedup parity spec for mention truncation): a weekly routine can be
    # mentioned by far more than five newsletters.
    MAX_SHAS = 20

    module_function

    # Ordered, deduplicated source-newsletter SHAs with the primary SHA first
    # when present. Mention entries may carry string or symbol keys (legacy
    # documents store nested hashes untouched by the top-level symbolize_keys),
    # so both are read.
    def shas(primary_sha, raw_shas, mentions = [], max_shas: MAX_SHAS)
      mentioned = Array(mentions).grep(Hash).map do |entry|
        entry[:newsletter_sha256] || entry["newsletter_sha256"]
      end
      [primary_sha, *Array(raw_shas), *mentioned].map(&:to_s).reject(&:empty?).uniq.first(max_shas)
    end

    def for_record(record)
      data = YearGroups.symbolize_keys(record)
      return [] unless data.is_a?(Hash)

      shas(data[:newsletter_sha256], data[:newsletter_sha256s], data[:mentions])
    end
  end
end
