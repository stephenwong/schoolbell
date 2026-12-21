# frozen_string_literal: true

require "spec_helper"

RSpec.describe "scripts/bootstrap.sh" do
  it "grants the deploy service account roles/run.admin per ADR 003" do
    script = File.read(File.expand_path("../../scripts/bootstrap.sh", __dir__))
    expect(script).to include('bind_project_roles "${DEPLOY_SA}" roles/run.admin')
    expect(script).not_to include("roles/run.developer")
  end
end
