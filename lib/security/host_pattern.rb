# frozen_string_literal: true

module SchoolBell
  module Security
    module HostPattern
      HOST_REGEX = /\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)*\z/

      # Strips exactly one trailing root dot (FQDN form). A double trailing
      # dot keeps one behind and still fails HOST_REGEX.
      def self.strip_trailing_dot(value)
        value.to_s.sub(/\.\z/, "")
      end
    end
  end
end
