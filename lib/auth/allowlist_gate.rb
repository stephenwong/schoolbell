# frozen_string_literal: true

require "rack/utils"

module SchoolBell
  module Auth
    class UnauthorizedEmailError < StandardError; end

    class AllowlistGate
      def initialize(allowed_emails)
        @allowed_emails = Array(allowed_emails)
                          .map { |e| normalize_email(e) }
                          .reject(&:empty?)
                          .uniq
                          .freeze

        raise ArgumentError, "allowed_emails must contain at least one email" if @allowed_emails.empty?
      end

      def allowed?(email:, email_verified:)
        return false unless email_verified == true

        candidate = normalize_email(email)
        return false if candidate.empty?

        match_count = 0
        @allowed_emails.each do |allowed_email|
          match_count += 1 if Rack::Utils.secure_compare(candidate, allowed_email)
        end
        match_count.positive?
      end

      def authorize!(email:, email_verified:)
        raise UnauthorizedEmailError, "Email is not verified" unless email_verified == true

        candidate = normalize_email(email)
        raise UnauthorizedEmailError, "Email is not allowlisted" unless allowed?(email: candidate, email_verified: true)

        candidate
      end

      private

      def normalize_email(email)
        email.to_s.strip.downcase
      end
    end
  end
end
