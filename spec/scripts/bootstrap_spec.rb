# frozen_string_literal: true

require "spec_helper"

RSpec.describe "scripts/bootstrap.sh" do
  it "grants the deploy service account roles/run.admin per ADR 003" do
    script = File.read(File.expand_path("../../scripts/bootstrap.sh", __dir__))
    expect(script).to include('bind_project_roles "${DEPLOY_SA}" roles/run.admin')
    expect(script).not_to include("roles/run.developer")
  end

  it "lists required and optional GitHub Actions variables in bootstrap output" do
    script = File.read(File.expand_path("../../scripts/bootstrap.sh", __dir__))
    expect(script).to include("PROD_OAUTH_REDIRECT_URI")
    expect(script).to include("TRUSTED_PROXY_CIDRS")
    expect(script).to include("AR_REPO=${AR_REPO}")
  end

  it "keeps the workflow AR_REPO overridable with a schoolbell default" do
    workflow = File.read(File.expand_path("../../.github/workflows/ci-cd.yml", __dir__))
    expect(workflow).to include("AR_REPO: ${{ vars.AR_REPO || 'schoolbell' }}")
  end
end
