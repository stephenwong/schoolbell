# frozen_string_literal: true

module SchoolBell
  module Ingestion
    # Browsers accept some characters in an address that URI doesn't, such as a space.
    module AddressEscaping
      UNESCAPED_REGEX = %r{%(?!\h\h)|[^\w\-.~:/?#@!$&'()*+,;=%]}n

      module_function

      # What is already escaped stays as it is.
      def escape_address(address)
        address.b.gsub(UNESCAPED_REGEX) { |byte| format("%%%02X", byte.ord) }
      end
    end
  end
end
