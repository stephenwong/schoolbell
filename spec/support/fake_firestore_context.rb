# frozen_string_literal: true

require_relative "fake_firestore"

RSpec.shared_context "fake firestore" do
  let(:store) { {} }
  let(:fake_client) { FakeFirestore::Client.new(store) }
end
