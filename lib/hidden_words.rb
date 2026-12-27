# frozen_string_literal: true

require_relative "dedup/deduper"
require_relative "field_lookup"
require_relative "text_scrub"
require_relative "validation_constants"

module SchoolBell
  # The family's hidden and keep words (BL-043). Works on records already read
  # and only decides what to show: nothing is changed or deleted.
  module HiddenWords
    # The plurals of school words that end in one "s", unlike "houses".
    ENDS_IN_S = /\A(?:bus|minibus|gas|campus|chorus|circus|bonus|focus)es\z/

    module_function

    # One rule for entries, titles and sections: "and" and "&" don't count, and
    # simple plurals are the same word.
    def words(text)
      (Dedup::Deduper.words(text) - ["and"]).map { |word| singular(word) }.reject(&:empty?)
    end

    # Entries as they are saved: tidied, without repeats or ones with no words.
    # The caller sets how many a list may hold.
    def clean(list)
      tidied = Array(list).map { |raw| tidy(raw) }
      tidied.reject { |entry| words(entry).empty? }.uniq { |entry| words(entry) }
    end

    # [shown, hidden], where hidden pairs each record with the word that hid it.
    def split(records, hidden_words:, keep_words:)
      hidden_entries = entries(hidden_words)
      keep_entries = entries(keep_words)
      shown = []
      hidden = []
      Array(records).each do |record|
        word = hiding_word(record, hidden_entries, keep_entries)
        word ? hidden.push([record, word]) : shown.push(record)
      end
      [shown, hidden]
    end

    def tidy(raw)
      text = TextScrub.scrub_string(raw).gsub(TextScrub::CONTROL_AND_BIDI_REGEX, "")
      TextScrub.strip_html_tags(text).strip.gsub(/\s+/, " ")
               .slice(0, ValidationConstants::MAX_HIDDEN_WORD_LENGTH).to_s.strip
    end

    def entries(list)
      Array(list).map { |entry| [entry, words(entry)] }.reject { |_entry, parts| parts.empty? }
    end

    def hiding_word(record, hidden_entries, keep_entries)
      return if hidden_entries.empty? || always_shown?(record)

      title = words(record[:title])
      return if keep_entries.any? { |_entry, parts| run_of?(title, parts) }

      section = words(record[:section_name])
      hidden_entries.find { |_entry, parts| run_of?(title, parts) || run_of?(section, parts) }&.first
    end

    # What a parent can only change from the app, or typed in themselves.
    def always_shown?(record)
      FieldLookup.calendar_linked?(record) || FieldLookup.reminder?(record) || record[:source].to_s == "manual"
    end

    def run_of?(text, parts)
      text.each_cons(parts.size).include?(parts)
    end

    def singular(word)
      return word.delete_suffix("ses") if ENDS_IN_S.match?(word) # "bus" loses its "s" below too
      return word.sub(/ches?\z/, "ch") if word.match?(/ches?\z/) # "creche" and "lunch" both add "s" or "es"
      return word.delete_suffix("es") if word.match?(/(?:ss|sh|x)es\z/)

      word.end_with?("ss") ? word : word.delete_suffix("s")
    end

    class << self
      private :tidy, :entries, :hiding_word, :always_shown?, :run_of?, :singular
    end
  end
end
