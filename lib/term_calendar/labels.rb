# frozen_string_literal: true

module SchoolBell
  module TermCalendar
    # Reads which school terms, and which year, a routine's label or a
    # newsletter's title names.
    module Labels
      TERM_REGEX = /\bTerm\s*([1-4])\b/i
      ONLY_A_TERM_REGEX = /\ATerm\s*[1-4]\z/i
      YEAR_REGEX = /\b(20\d{2})\b/
      # A postcode can look like a year, as in "NSW 2029 Term 1".
      POSTCODE_REGEX = /\bNSW,?\s+\d{4}\b/i
      # "Term 1 2027" or "2027 Term 1".
      TERM_YEAR_REGEX = /(?:\b(20\d{2}),?\s+)?\bTerm\s*[1-4]\b(?:[\s,(]+(20\d{2})\b)?/i
      WEEK_REGEX = /\bWeek\s*(\d{1,2})\b/i
      SEMESTER_REGEX = /\bSemester\s*([12])\b/i
      # "All year" and "All year 2027", but not "All Year 3 students" or "All year groups".
      WHOLE_YEAR_REGEX = %r{
        \b(?:all|whole|full)[ -]year\b(?!\s*(?:\d(?!\d{3})|group|level))|\b(?:all|each|every)\ terms?\b
        |\bsemesters?\s*1\s*(?:and|to|[-–&+/])\s*(?:semester\s*)?2\b
      }xi
      NEXT_TERM_REGEX = /\b(?:next|following|upcoming)\s+(?:school\s+)?term\b/i
      JOINER = %r{\s*(?:,\s*and\b|and\b|to\b|[-–—,/&+])\s*}i
      # " 2026", ", 2026" or " (2026)" after a term.
      YEAR = /(?:,?\s+\(?20\d{2}\b\)?)?/
      # A bare number after "Term 2" is a term only where the phrase ends, so a
      # date or a time ("Term 2 - 4 May", "Term 2 - 3.15pm") is left alone.
      SEVERAL_TERMS_REGEX = /
        \bTerms\s*[1-4]\b#{YEAR}(?:#{JOINER}(?:Term\s*)?[1-4]\b(?![:.]\d)#{YEAR})+
        |\bTerm\s*[1-4]\b#{YEAR}(?:#{JOINER}Term\s*[1-4]\b#{YEAR})+
        |\bTerm\s*[1-4](?:#{JOINER}[1-4]\b)+(?=\s*(?:\z|[,;)]|20\d{2}))
      /xi
      RANGE_REGEX = /[-–—]|\bto\b/i
      # "Weeks 5 to 10" or "Week 5 until Week 8". After a single "Week 5", a bare
      # number can be a date or a time ("Week 5 - 10 November").
      WEEK_JOINER = /\s*(?<joiner>[-–—&]|\b(?:to|until|till|and)\b)\s*/i
      WEEK_RANGE_REGEX = /
        \b(?:Weeks\s*(?<first>\d{1,2})#{WEEK_JOINER}(?:Weeks?\s*)?|Week\s*(?<first>\d{1,2})#{WEEK_JOINER}Week\s*)
        (?<last>\d{1,2})\b
      /xi
      WEEK_ONWARDS_REGEX = /\b(?:from|starting|starts|since)\s+Week\s*(\d{1,2})\b|\bWeek\s*(\d{1,2})\s+onwards?\b/i
      UNTIL_WEEK_REGEX = /\b(?:until|till|up\s+to)\s+(?:the\s+end\s+of\s+)?Week\s*(\d{1,2})\b/i
      # The only other words, besides a term or a year, that a label can have and still be
      # read as its weeks. "Closed until Week 3" or "Weeks 2-4 plus 6-8" mean something else.
      WORDS_BESIDE_WEEKS = %w[during for from in inclusive of only starting the this].freeze

      ORDINALS = { "first" => "1", "second" => "2", "third" => "3", "fourth" => "4" }.freeze
      ORDINAL_REGEX = /\b(#{ORDINALS.keys.join("|")})\s+(term|semester)\b/i
      NUMBER_WORDS = { "one" => "1", "two" => "2", "three" => "3", "four" => "4" }.freeze
      NUMBER_WORD_REGEX = /\b(?:#{NUMBER_WORDS.keys.join("|")})\b/i
      NUMBERS_IN_WORDS_REGEX = %r{
        \b(?:terms?|semesters?)\s+#{NUMBER_WORD_REGEX}
        (?:(?:\s*,\s*#{NUMBER_WORD_REGEX})*(?:\s*,)?\s*(?:and|to|[-–&+/])\s*#{NUMBER_WORD_REGEX})*
      }xi

      module_function

      # Every term the text names, in order. "Semester 2" is Terms 3 and 4.
      def terms(text)
        text = in_digits(text)
        several = SEVERAL_TERMS_REGEX.match(text)
        return listed_terms(several[0]) if several
        return [term(text)] if term(text)
        return [1, 2, 3, 4] if WHOLE_YEAR_REGEX.match?(text)

        semester = SEMESTER_REGEX.match(text)
        return [] unless semester

        semester[1] == "1" ? [1, 2] : [3, 4]
      end

      def term(text)
        match = TERM_REGEX.match(in_digits(text))
        match ? match[1].to_i : nil
      end

      def without_postcode(text)
        text.to_s.gsub(POSTCODE_REGEX, "")
      end

      # The year printed beside the first term the text names.
      def term_year(text)
        before, after = TERM_YEAR_REGEX.match(in_digits(without_postcode(text)))&.captures
        (after || before)&.to_i
      end

      # A label that says more than "Term 4", such as "First and third Friday".
      def beyond_term(text)
        text = text.to_s.strip
        text unless text.empty? || ONLY_A_TERM_REGEX.match?(text)
      end

      def next_term?(text)
        NEXT_TERM_REGEX.match?(text.to_s)
      end

      # "Term Two", "second term" and "T2" all mean "Term 2".
      def in_digits(text)
        text = text.to_s.gsub(/\bT([1-4])\b/, 'Term \1').gsub(/\bsem\.?\s*([12])\b/i, 'Semester \1')
        text = text.gsub(ORDINAL_REGEX) { "#{Regexp.last_match(2)} #{ORDINALS.fetch(Regexp.last_match(1).downcase)}" }
        text.gsub(NUMBERS_IN_WORDS_REGEX) do |words|
          words.gsub(NUMBER_WORD_REGEX) { |word| NUMBER_WORDS.fetch(word.downcase) }
        end
      end

      def year(text)
        years(text).first
      end

      def years(text)
        text.to_s.scan(YEAR_REGEX).flatten.map(&:to_i)
      end

      def week(text)
        match = WEEK_REGEX.match(text.to_s)
        match ? match[1].to_i : nil
      end

      # The first and last week that the text names. "Week 5 onwards" has no last
      # week and "until Week 8" no first. Nil when it names no run of weeks, because
      # "Week 6" alone can be the week a routine starts, changes or is only on. Nil too
      # when it says anything else, so that the caller keeps the whole term.
      def week_range(text)
        text = in_digits(text)
        run = [WEEK_RANGE_REGEX, WEEK_ONWARDS_REGEX, UNTIL_WEEK_REGEX].filter_map { |regex| regex.match(text) }.first
        return unless run && only_weeks?("#{run.pre_match} , #{run.post_match}")
        return listed_weeks(run) if run.regexp == WEEK_RANGE_REGEX

        week = run.captures.compact.first.to_i
        run.regexp == UNTIL_WEEK_REGEX ? [nil, week] : [week, nil]
      end

      def only_weeks?(rest)
        # The comma stands for the weeks: "Weeks 9-10 & next term", "From Week 9 - Term 1".
        return false if rest.match?(%r{[&+/]|,\s*[-–—]})

        # With two terms, the weeks can belong to either: "Term 3 until Week 5, Term 4".
        return false if [NEXT_TERM_REGEX, TERM_REGEX].sum { |regex| rest.scan(regex).size } > 1

        rest = [NEXT_TERM_REGEX, TERM_REGEX, YEAR_REGEX].reduce(rest) { |left, regex| left.gsub(regex, " ") }
        (rest.downcase.scan(/[[:alnum:]]+/) - WORDS_BESIDE_WEEKS).empty?
      end
      private_class_method :only_weeks?

      # "Weeks 5 and 6" is a run of weeks, but "Weeks 5 and 9" leaves a gap.
      def listed_weeks(range)
        first, last = range.values_at(:first, :last).map(&:to_i)
        [first, last] unless range[:joiner].match?(/and|&/i) && last != first + 1
      end
      private_class_method :listed_weeks

      def listed_terms(text)
        numbers = text.scan(/(?<!\d)[1-4]\b/).map(&:to_i).uniq
        return numbers unless numbers.size == 2 && RANGE_REGEX.match?(text)

        first, last = numbers
        first < last ? (first..last).to_a : numbers
      end
      private_class_method :listed_terms
    end
  end
end
