# frozen_string_literal: true

require_relative "fake_deps"
require_relative "children_fixtures"

RSpec.shared_context "signed-in events page" do
  include_context "rack app with fake deps"
  include ChildrenFixtures

  let(:fp1) { "a" * 64 }
  let(:fp2) { "b" * 64 }
  let(:fp_non_htmx) { "c" * 64 }

  before { sign_in_via_callback(mocks[:oauth]) }
end
