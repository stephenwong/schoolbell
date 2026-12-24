# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

RSpec.describe "SchoolBell form protection (CSRF)" do
  include_context "rack app with fake deps"

  it "refuses a post without a token wherever the check is made" do
    sign_in_via_callback(mocks[:oauth])
    paths = [
      "/routines/#{"a" * 64}/skip", "/settings/children", "/newsletters/fetch", "/notices/#{"a" * 64}/skip",
      "/demo/notices/demo-1/approve", "/demo/routines", "/demo/routines/demo-r-1/sync",
      "/demo/newsletters/fetch", "/demo/newsletters/demo-n-1/rescan", "/auth/logout", "/auth/disconnect"
    ]

    seen = paths.to_h do |path|
      post path, {}
      [path, last_response.status]
    end

    expect(seen).to eq(paths.to_h { |path| [path, 403] })
  end
end
