# frozen_string_literal: true

require "forwardable"
require_relative "firestore_rest_client"

require_relative "collection_helpers"
require_relative "newsletter_store"
require_relative "notice_store"
require_relative "oauth_token_collection"
require_relative "rate_limit_store"
require_relative "routine_store"
require_relative "session_revocation_store"
require_relative "settings_store"
require_relative "usage_counter_store"

module SchoolBell
  module Store
    class FirestoreRepo
      extend Forwardable

      attr_reader :prefix, :newsletters, :notices, :routines, :oauth_tokens,
                  :usage_counters, :settings, :session_revocations, :rate_limits

      def_delegator :@newsletters, :get, :get_newsletter
      def_delegator :@newsletters, :list, :list_newsletters
      def_delegator :@newsletters, :save, :save_newsletter
      def_delegator :@newsletters, :delete, :delete_newsletter

      def_delegator :@notices, :get, :get_notice
      def_delegator :@notices, :list, :list_notices
      def_delegator :@notices, :upsert, :upsert_notice
      def_delegator :@notices, :fill_blanks, :fill_notice_blanks
      def_delegator :@notices, :update_fields, :update_notice_fields
      def_delegator :@notices, :update_sync, :update_notice_sync
      def_delegator :@notices, :bulk_update_sync, :bulk_update_notice_sync
      def_delegator :@notices, :reassign_newsletter_sha256, :reassign_notice_newsletter_sha256
      # Deduper-sweep-only conditional writes: applied only when the notice
      # is still pending with no cal_event_id; return the notice or nil.
      def_delegator :@notices, :skip_if_pending_unlinked, :skip_notice_if_pending_unlinked
      def_delegator :@notices, :flag_possible_duplicate_if_pending_unlinked,
                    :flag_notice_possible_duplicate_if_pending_unlinked
      def_delegator :@notices, :merge_into, :merge_notice_into
      def_delegator :@notices, :merge_batch, :merge_notices_batch
      def_delegator :@notices, :delete, :delete_notice
      def_delegator :@notices, :delete_skipped, :delete_skipped_notices
      def_delegator :@notices, :set_to_do_done, :set_notice_to_do_done
      def_delegator :@notices, :save_reminder, :save_notice_reminder
      def_delegator :@notices, :keep_reminder_link, :keep_notice_reminder_link
      def_delegator :@notices, :clear_reminder, :clear_notice_reminder
      def_delegator :@notices, :clear_calendar_link, :clear_notice_calendar_link
      def_delegator :@notices, :bring_back, :bring_back_notice
      def_delegator :@notices, :use_prep_idea, :use_notice_prep_idea

      def_delegator :@routines, :get, :get_routine
      def_delegator :@routines, :list, :list_routines
      def_delegator :@routines, :upsert, :upsert_routine
      def_delegator :@routines, :create, :create_routine
      def_delegator :@routines, :update_fields, :update_routine_fields
      def_delegator :@routines, :update_sync, :update_routine_sync
      def_delegator :@routines, :clear_calendar_link, :clear_routine_calendar_link
      def_delegator :@routines, :bring_back, :bring_back_routine
      def_delegator :@routines, :reassign_newsletter_sha256, :reassign_routine_newsletter_sha256
      def_delegator :@routines, :delete, :delete_routine

      def_delegator :@oauth_tokens, :get, :get_oauth_token
      def_delegator :@oauth_tokens, :upsert, :upsert_oauth_token
      def_delegator :@oauth_tokens, :delete, :delete_oauth_token

      def_delegator :@settings, :family_settings
      def_delegator :@settings, :save_default_year_groups
      def_delegator :@settings, :save_children
      def_delegator :@settings, :save_hidden_words
      def_delegator :@settings, :save_no_school_dates
      def_delegator :@settings, :finish_guide
      def_delegators :@settings, :save_care_reminder, :clear_care_reminder

      def_delegator :@session_revocations, :min_version, :session_min_version
      def_delegator :@session_revocations, :bump!, :revoke_sessions!

      def initialize(client: nil, project_id: ENV.fetch("FIRESTORE_PROJECT_ID", nil),
                     prefix: ENV.fetch("FIRESTORE_PREFIX", ""), logger: nil)
        @client = client || self.class.build_default_client(project_id, logger: logger)
        @prefix = prefix.to_s
        @newsletters = NewsletterStore.new(client: @client, prefix: @prefix)
        @notices = NoticeStore.new(client: @client, prefix: @prefix)
        @routines = RoutineStore.new(client: @client, prefix: @prefix)
        @oauth_tokens = OAuthTokenCollection.new(client: @client, prefix: @prefix)
        @usage_counters = UsageCounterStore.new(client: @client, prefix: @prefix)
        @settings = SettingsStore.new(client: @client, prefix: @prefix)
        @session_revocations = SessionRevocationStore.new(client: @client, prefix: @prefix)
        @rate_limits = RateLimitStore.new(client: @client, prefix: @prefix)
      end

      # BL-021 Phase 3b: the default client is the REST client (ADR-022);
      # construction is network-free (credentials resolve on first request).
      def self.build_default_client(project_id, logger: nil)
        FirestoreRestClient.new(project_id: project_id, logger: logger)
      end
    end
  end
end
