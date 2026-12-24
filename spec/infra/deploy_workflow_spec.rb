# frozen_string_literal: true

require "spec_helper"
require_relative "../support/repo_file_helpers"

# Locks the reusable Terraform deploy workflow (S9 split of ci-cd.yml):
# tip-guard ordering and gating, docs-pattern copy, plan/apply strings, and
# the post-apply smoke test. Caller gating/stubs live in ci_workflow_spec.rb.
RSpec.describe "Deploy Terraform reusable workflow" do
  include RepoFileHelpers

  def deploy_workflow
    read_repo_file(".github/workflows/deploy-terraform.yml")
  end

  def steps
    workflow_yaml("deploy-terraform.yml").dig("jobs", "terraform-apply", "steps")
  end

  def step(name)
    steps.find { |candidate| candidate["name"] == name } || raise("no step #{name}")
  end

  it "guards terraform-apply with a docs-aware tip check inside the deploy lock" do
    after_guard = steps.drop_while { |candidate| candidate["id"] != "tip-guard" }.drop(1)

    expect(after_guard.map { |candidate| candidate["name"] })
      .to eq(["Authenticate to Google Cloud (Terraform WIF)", "Set up Terraform", "Terraform init", "Terraform plan",
              "Terraform apply", "Smoke test public hostname"])
    # Every step after the guard is skipped when a newer push has taken over, a new one included.
    expect(after_guard.map { |candidate| candidate["if"] }).to all(eq("steps.tip-guard.outputs.proceed == 'true'"))
  end

  it "smoke-tests /demo and /auth/login on the public hostname after apply" do
    smoke = step("Smoke test public hostname")["run"]

    ["oauth_redirect_uri", "/demo", "/auth/login", '"${demo_code}" = "200"', '"${login_code}" = "302"']
      .each { |part| expect(smoke).to include(part) }
    expect(smoke).not_to include("/healthz")
  end

  it "plans and applies prod.tfvars with the pushed image tag as the Terraform SA via WIF" do
    expect(deploy_workflow).to match(
      /terraform plan .*-var-file=prod\.tfvars .*-var="image_tag=\$\{GITHUB_SHA\}" .*-out=tfplan/
    )
    expect(deploy_workflow).to match(/terraform apply .*-auto-approve tfplan/)
    # Without it, a second try finds nothing to change and passes, while the old version still runs.
    expect(deploy_workflow).to match(/terraform plan .*-var="deploy_run=\$\{GITHUB_RUN_ID\}-\$\{GITHUB_RUN_ATTEMPT\}"/)
    expect(read_repo_file("terraform/cloud_run.tf"))
      .to match(/template \{\n\s+labels\s+=\s+\{ deploy_run = var\.deploy_run \}/)
    expect(deploy_workflow).to include("terraform init -input=false -no-color")
  end
end
