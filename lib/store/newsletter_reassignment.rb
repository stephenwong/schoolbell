# frozen_string_literal: true

module SchoolBell
  module Store
    # Reconciliation-only (BL-025/BL-027): moves events or routines from one
    # newsletter to another, changing no other field. Shared by both stores,
    # which supply `reassignable_records` and `update_existing`. It uses
    # update_existing because update_fields filters newsletter_sha256 out and
    # upsert keeps the existing SHA by design.
    module NewsletterReassignment
      def reassign_newsletter_sha256(from_sha256:, to_sha256:)
        from = from_sha256.to_s
        to = to_sha256.to_s
        return 0 if from.empty? || to.empty? || from == to

        reassignable_records.count do |record|
          updates = newsletter_reassign_updates(record, from, to)
          update_existing(record[:fingerprint], updates) if updates
        end
      end

      private

      # Minimal rewrite moving +from+ to +to+ in whichever provenance fields
      # carry it, or nil when the record never references +from+.
      # newsletter_sha256s keeps its order (primary first) with the first
      # occurrence of +to+ retained on dedup. Routines have no mentions.
      def newsletter_reassign_updates(record, from, to)
        shas = Array(record[:newsletter_sha256s])
        mentions = Array(record[:mentions])
        updates = {}
        updates[:newsletter_sha256] = to if record[:newsletter_sha256].to_s == from
        updates[:newsletter_sha256s] = shas.map { |sha| sha == from ? to : sha }.uniq if shas.include?(from)
        if mentions.any? { |mention| mention[:newsletter_sha256].to_s == from }
          updates[:mentions] = mentions.map do |mention|
            mention[:newsletter_sha256].to_s == from ? mention.merge(newsletter_sha256: to) : mention
          end
        end
        updates unless updates.empty?
      end
    end
  end
end
