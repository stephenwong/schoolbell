# frozen_string_literal: true

require "forwardable"
require "google/cloud/firestore"

require_relative "collection_helpers"
require_relative "newsletter_store"
require_relative "notice_store"
require_relative "oauth_token_collection"
require_relative "routine_store"
require_relative "session_revocation_store"
require_relative "settings_store"
require_relative "usage_counter_store"

module SchoolBell
  module Store
    class NotFoundError < StandardError; end

    class FirestoreRepo
      extend Forwardable
      include CollectionHelpers

      TTL_DAYS = UsageCounterStore::TTL_DAYS
      NOTICE_TTL_DAYS = NoticeStore::TTL_DAYS
      SECONDS_PER_DAY = CollectionHelpers::SECONDS_PER_DAY
      MUTABLE_NOTICE_FIELDS = NoticeStore::MUTABLE_NOTICE_FIELDS
      UPSERTABLE_NOTICE_FIELDS = NoticeStore::UPSERTABLE_NOTICE_FIELDS

      attr_reader :prefix, :newsletters, :notices, :routines, :oauth_tokens,
                  :usage_counters, :settings, :session_revocations

      def_delegator :@newsletters, :get, :get_newsletter
      def_delegator :@newsletters, :list, :list_newsletters
      def_delegator :@newsletters, :save, :save_newsletter

      def_delegator :@notices, :get, :get_notice
      def_delegator :@notices, :list, :list_notices
      def_delegator :@notices, :upsert, :upsert_notice
      def_delegator :@notices, :update_fields, :update_notice_fields
      def_delegator :@notices, :update_sync, :update_notice_sync
      def_delegator :@notices, :bulk_update_sync, :bulk_update_notice_sync
      def_delegator :@notices, :flag_possible_duplicate, :flag_notice_possible_duplicate
      def_delegator :@notices, :merge_into, :merge_notice_into
      def_delegator :@notices, :merge_batch, :merge_notices_batch
      def_delegator :@notices, :delete, :delete_notice
      def_delegator :@notices, :delete_skipped, :delete_skipped_notices

      def_delegator :@routines, :get, :get_routine
      def_delegator :@routines, :list, :list_routines
      def_delegator :@routines, :upsert, :upsert_routine
      def_delegator :@routines, :create, :create_routine
      def_delegator :@routines, :update_fields, :update_routine_fields
      def_delegator :@routines, :update_sync, :update_routine_sync
      def_delegator :@routines, :delete, :delete_routine

      def_delegator :@oauth_tokens, :get, :get_oauth_token
      def_delegator :@oauth_tokens, :upsert, :upsert_oauth_token
      def_delegator :@oauth_tokens, :delete, :delete_oauth_token

      def_delegator :@usage_counters, :get, :get_usage_counter
      def_delegator :@usage_counters, :touch, :touch_usage_counter

      def_delegator :@settings, :get_default_year_groups
      def_delegator :@settings, :save_default_year_groups

      def_delegator :@session_revocations, :min_version, :session_min_version
      def_delegator :@session_revocations, :bump!, :revoke_sessions!

      def initialize(client: nil, project_id: ENV.fetch("FIRESTORE_PROJECT_ID", nil),
                     prefix: ENV.fetch("FIRESTORE_PREFIX", ""))
        @client = client || Google::Cloud::Firestore.new(project_id: project_id)
        @prefix = prefix.to_s
        @newsletters = NewsletterStore.new(client: @client, prefix: @prefix)
        @notices = NoticeStore.new(client: @client, prefix: @prefix)
        @routines = RoutineStore.new(client: @client, prefix: @prefix)
        @oauth_tokens = OAuthTokenCollection.new(client: @client, prefix: @prefix)
        @usage_counters = UsageCounterStore.new(client: @client, prefix: @prefix)
        @settings = SettingsStore.new(client: @client, prefix: @prefix)
        @session_revocations = SessionRevocationStore.new(client: @client, prefix: @prefix)
      end
    end
  end
end
