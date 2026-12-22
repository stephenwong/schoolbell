# frozen_string_literal: true

module SchoolBell
  module Security
    # Builds fresh plain-text Rack triples and dups frozen templates.
    # dup_response dups the headers hash and body array as well as the
    # outer array, so callers may mutate the result without polluting a
    # shared frozen template.
    module PlainTextResponse
      def self.build(status, text, headers: {})
        [status, { "content-type" => "text/plain" }.merge(headers), [text]]
      end

      def self.dup_response(response)
        [response[0], response[1].dup, response[2].dup]
      end
    end
  end
end
