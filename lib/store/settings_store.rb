# frozen_string_literal: true

require_relative "collection_helpers"
require_relative "../hidden_words"
require_relative "../text_scrub"
require_relative "../validation_constants"
require_relative "../year_groups"

module SchoolBell
  module Store
    class SettingsStore
      include CollectionHelpers

      COLLECTION = "settings"
      FAMILY_DOC_ID = "family"

      # Everything the family document holds. `children` is nil when no
      # `children` key has ever been saved (legacy settings). A missing
      # `guide_finished_by` means nobody has finished the guide.
      FamilySettings = Data.define(:children, :default_year_groups, :guide_finished_by,
                                   :hidden_words, :keep_words, :no_school_dates, :care_reminders) do
        def guide_finished?(sub)
          guide_finished_by.include?(sub.to_s)
        end
      end

      def family_settings
        settings_from(fetch_family_data || {})
      end

      def save_default_year_groups(groups, now: Time.now.utc)
        save_family_fields(now) { { default_year_groups: sanitize_default_year_groups(groups) } }
          .fetch(:default_year_groups)
      end

      # The lists that parents edit. Give a list to save it, or a block to work it out
      # from the settings as they are inside the transaction, so that two parents
      # saving at the same moment are both kept. The block may run twice, and
      # nothing is saved if it returns nil.
      def save_children(children = nil, now: Time.now.utc)
        saved = save_family_fields(now) do |settings|
          list = block_given? ? yield(settings) : Array(children)
          { children: sanitize_children(list) } if list
        end
        saved&.fetch(:children)
      end

      # BL-043: both lists in one write. A block returns the two of them.
      def save_hidden_words(hidden_words = nil, keep_words = nil, now: Time.now.utc)
        save_family_fields(now) do |settings|
          hidden, keep = lists = block_given? ? yield(settings) : [hidden_words, keep_words]
          { hidden_words: sanitize_word_list(hidden), keep_words: sanitize_word_list(keep) } if lists
        end
      end

      # BL-037: the days off that parents typed, nearest first.
      def save_no_school_dates(dates = nil, now: Time.now.utc)
        saved = save_family_fields(now) do |settings|
          list = block_given? ? yield(settings) : Array(dates)
          { no_school_dates: sanitize_no_school_dates(list) } if list
        end
        saved&.fetch(:no_school_dates)
      end

      # BL-034: records who has finished or closed the Getting started card, by
      # account `sub`. Adds to the list inside the transaction, so two parents finishing at
      # the same moment are both kept.
      def finish_guide(sub, now: Time.now.utc)
        doc_ref = col(COLLECTION).doc(FAMILY_DOC_ID)
        transactional_upsert(doc_ref, { updated_at: now }, now) do |existing, payload, _exists|
          payload.merge(guide_finished_by: Array(existing[:guide_finished_by]) | [sub.to_s])
        end
      end

      # BL-037: the reminders to arrange care that are in Google Calendar, by first
      # day off. A public holiday has no event to keep one on. Both change the list
      # inside the transaction, as finish_guide does. Past ones go, and stay in Google.
      def save_care_reminder(date, event_id:, remind_on:, now: Time.now.utc)
        change_care_reminders(now) do |reminders|
          reminders.select { |saved_date, _reminder| saved_date >= now.getlocal.to_date.iso8601 }
                   .merge(date => { event_id: event_id, remind_on: remind_on, saved_at: now.iso8601(6) })
        end
      end

      # Only the one that was read. Taken out and added back, it has the same ID.
      def clear_care_reminder(date, reminder, now: Time.now.utc)
        change_care_reminders(now) do |reminders|
          same = reminders[date]&.slice(:event_id, :saved_at) == reminder.slice(:event_id, :saved_at)
          same ? reminders.except(date) : reminders
        end
      end

      private

      def settings_from(data)
        FamilySettings.new(
          children: data.key?(:children) ? sanitize_children(data[:children]) : nil,
          default_year_groups: year_groups_from(data),
          guide_finished_by: Array(data[:guide_finished_by]),
          hidden_words: sanitize_word_list(data[:hidden_words]),
          keep_words: sanitize_word_list(data[:keep_words]),
          no_school_dates: sanitize_no_school_dates(data[:no_school_dates]),
          care_reminders: care_reminders_from(data)
        )
      end

      def change_care_reminders(now)
        doc_ref = col(COLLECTION).doc(FAMILY_DOC_ID)
        transactional_upsert(doc_ref, { updated_at: now }, now) do |existing, payload, _exists|
          payload.merge(care_reminders: yield(care_reminders_from(existing)))
        end
      end

      def care_reminders_from(data)
        (data[:care_reminders] || {}).to_h { |date, reminder| [date.to_s, symbolize_keys(reminder)] }
      end

      # Derived from the configured children once a `children` key exists on the
      # family document (even when empty); falls back to the legacy stored
      # `default_year_groups` for documents predating children.
      def year_groups_from(data)
        return derived_year_groups(data[:children]) if data.key?(:children)

        sanitize_default_year_groups(data[:default_year_groups])
      end

      def fetch_family_data
        fetch_record(COLLECTION, FAMILY_DOC_ID) { |_id, data| symbolize_keys(data) }
      end

      # Returns the fields that were saved, or nil.
      def save_family_fields(now)
        fields = nil
        doc_ref = col(COLLECTION).doc(FAMILY_DOC_ID)
        transactional_upsert(doc_ref, { updated_at: now }, now) do |existing, payload, _exists|
          fields = yield(settings_from(existing))
          payload.merge(fields) if fields
        end
        fields
      end

      def sanitize_word_list(raw)
        HiddenWords.clean(raw).first(ValidationConstants::MAX_HIDDEN_WORDS)
      end

      def canonical_year_groups(groups)
        YearGroups::PRIMARY_YEAR_GROUPS.select { |group| groups.include?(group) }
      end

      # Canonical allowlist filtering shared by save and the legacy read
      # path: scrub + strip each value, then keep PRIMARY_YEAR_GROUPS in
      # canonical order (deduplicated, fail-open to []).
      def sanitize_default_year_groups(groups)
        requested = Array(groups).map { |g| TextScrub.scrub_string(g).strip }.uniq
        canonical_year_groups(requested)
      end

      def derived_year_groups(raw_children)
        years = sanitize_children(raw_children).map { |child| child[:year_group] }
        canonical_year_groups(years)
      end

      def sanitize_children(raw_children)
        seen = {}
        sanitized = []
        Array(raw_children).each do |child|
          next unless child.is_a?(Hash)

          name = sanitize_child_name(child_field(child, :name))
          year = TextScrub.scrub_string(child_field(child, :year_group)).strip
          next if name.empty? || !YearGroups::PRIMARY_YEAR_GROUPS.include?(year)

          key = [name, year]
          next if seen.key?(key)

          seen[key] = true
          sanitized << { name: name, year_group: year }
          break if sanitized.size >= ValidationConstants::MAX_CHILDREN
        end
        sanitized
      end

      def sanitize_child_name(raw_name) = clean_line(raw_name, ValidationConstants::MAX_CHILD_NAME_LENGTH)

      def clean_line(raw, max_length)
        scrubbed = TextScrub.scrub_string(raw)
                            .gsub(TextScrub::CONTROL_AND_BIDI_REGEX, "")
        TextScrub.strip_html_tags(scrubbed)
                 .strip.gsub(/\s+/, " ")
                 .slice(0, max_length).to_s.strip
      end

      # The page has already refused what it can't use, with a message.
      def sanitize_no_school_dates(raw_dates)
        dates = Array(raw_dates).grep(Hash).filter_map { |date| sanitize_no_school_date(symbolize_keys(date)) }
        dates.uniq.sort_by { |date| date[:start_date] }.first(ValidationConstants::MAX_NO_SCHOOL_DATES)
      end

      def sanitize_no_school_date(date)
        first, last = date.values_at(:start_date, :end_date).map do |iso|
          ValidationConstants.normalize_iso_date(iso.to_s)
        end
        return unless first

        label = clean_line(date[:label], ValidationConstants::MAX_NO_SCHOOL_LABEL_LENGTH)
        { start_date: first, end_date: (last if last && last > first), label: (label unless label.empty?),
          year_groups: sanitize_default_year_groups(date[:year_groups]) }
      end

      def child_field(child, key)
        child.key?(key) ? child[key] : child[key.to_s]
      end
    end
  end
end
