# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../../lib/store/oauth_token_collection"

RSpec.describe SchoolBell::Store::OAuthTokenCollection do
  let(:store) { {} }
  let(:fake_client) { FakeFirestore::Client.new(store) }
  let(:oauth_tokens) { described_class.new(client: fake_client, prefix: "staging_") }
  let(:encrypted_token) do
    { ciphertext: "ct1", iv: "iv1", auth_tag: "tag1", key_version: 1 }
  end

  it "stores oauth token without calendar_id or plaintext access_token fields" do
    oauth_tokens.upsert(
      sub: "sub-1",
      email: "parent1@household.test",
      encrypted_refresh_token: encrypted_token,
      access_token: "ya29.should-not-be-stored",
      scope: "openid email profile https://www.googleapis.com/auth/calendar.events"
    )

    raw = store["staging_oauth_tokens"]["sub-1"]
    expect(raw).not_to have_key(:calendar_id)
    expect(raw).not_to have_key(:access_token)
    expect(raw[:email]).to eq("parent1@household.test")
    expect(raw[:encrypted_refresh_token]).to eq(encrypted_token)
    expect(oauth_tokens.get("sub-1")).not_to have_key(:access_token)
  end

  it "never overwrites an existing encrypted_refresh_token with nil" do
    oauth_tokens.upsert(
      sub: "sub-1",
      email: "parent1@household.test",
      encrypted_refresh_token: encrypted_token,
      scope: "openid email"
    )

    oauth_tokens.upsert(
      sub: "sub-1",
      email: "parent1@household.test",
      encrypted_refresh_token: nil,
      scope: "openid email profile https://www.googleapis.com/auth/calendar.events"
    )

    token = oauth_tokens.get("sub-1")
    expect(token[:encrypted_refresh_token]).to eq(encrypted_token)
    expect(token[:scope]).to include("calendar.events")
  end

  it "returns nil when oauth token does not exist and supports deletion" do
    expect(oauth_tokens.get("missing")).to be_nil

    oauth_tokens.upsert(sub: "sub-1", email: "parent1@household.test", encrypted_refresh_token: encrypted_token)
    oauth_tokens.delete("sub-1")
    expect(oauth_tokens.get("sub-1")).to be_nil
  end
end
