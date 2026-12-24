# frozen_string_literal: true

module SchoolBell
  module TextScrub
    # A bracket before a number compares ("<5 free, adults >=18 $5").
    BEFORE_NUMBER = /(?=\s*=?\s*\$?\.?\d)/
    HTML_TAG_REGEX = %r{<[a-zA-Z/!?][^>]*>}
    STRAY_BRACKET_REGEX = /[<>](?!#{BEFORE_NUMBER})/
    # Tags inside tags ("<<b>script>") take a round each. Brackets left after
    # these rounds are removed as strays, so no tag survives either way.
    TAG_ROUNDS = 10
    # Takes the letter on each side too, so the address can be kept apart from it.
    # No colon: Outlook writes an address as "a@b.example<mailto:a@b.example>".
    BRACKETED_EMAIL_REGEX = /([[:word:]]?)<([^<>\s@:]+@[^<>\s@:]+)>([[:word:]]?)/
    CONTROL_AND_BIDI_REGEX = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F\u202A-\u202E\u2066-\u2069]/
    # A link, or a whole email address (matched so it can be kept).
    # The bare-host alternative requires an alphabetic TLD of 2+ chars and,
    # without a path, rejects common file extensions so "form.pdf", "2026.08",
    # "e.g.", and "3.5km" survive while "evil.test/phish" is stripped (#87).
    # Text comes from an AI reply, so keep this linear (Regexp.linear_time?).
    LINK_PATTERN = %r{
      (?:https?|ftp):\S+
      |(?<!\w)//\S+
      |(?:javascript|vbscript|mailto):\s*\S+
      |data:\s*(?:[,;]|(?:text|image|audio|video|font|application|multipart|message|model)/)\S*
      |\bwww\.\S+
      |(?<email>(?<![\w@.+-])[\w.+-]+@[a-z0-9][a-z0-9.-]*)
      |(?<![\w@.])(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+
        (?:[a-z]{2,}/\S*|(?!(?:pdf|docx?|xlsx?|pptx?|zip|jpe?g|png|gif|txt|csv)\b)[a-z]{2,})
    }xi
    # "5pm.No late notes" and "2pm.Parents/carers welcome" look like links but
    # are two sentences.
    JOINED_SENTENCES = %r{\A(?!(?i:www)\.)[\w.-]+\.\p{Upper}[\w-]*(?:/\S*)?\z}

    module_function

    def scrub_string(value)
      text = value.to_s
      text = text.dup.force_encoding(Encoding::UTF_8) if text.encoding == Encoding::BINARY
      text.valid_encoding? ? text : text.scrub("")
    end

    def strip_html_tags(text)
      cleaned = scrub_string(text).gsub(BRACKETED_EMAIL_REGEX) do
        Regexp.last_match.captures.reject(&:empty?).join(" ")
      end
      TAG_ROUNDS.times { break unless cleaned.gsub!(HTML_TAG_REGEX, "") }
      cleaned.gsub(STRAY_BRACKET_REGEX, "")
    end

    # Removes links, except those the block allows. Joined sentences keep their
    # words and gain the missing space, so no bare host is left either way.
    def strip_links(text, &allowed)
      text.gsub(LINK_PATTERN) do |link|
        next link if Regexp.last_match(:email) || allowed&.call(link)
        next "" unless JOINED_SENTENCES.match?(link)

        link.split(/\.(?=\p{Upper})/).map { |sentence| strip_links(sentence, &allowed) }.join(". ")
      end
    end
  end
end
