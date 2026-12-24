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

  def deploy_job
    job_section(text: deploy_workflow, job: "terraform-apply")
  end

  it "is a workflow_call reusable workflow with production environment and the permissions pair" do
    expect(deploy_workflow).to match(/^on:\s*\n\s+workflow_call:/)
    expect(deploy_job).to include("name: Terraform Apply (Production)")
    expect(deploy_job).to include("runs-on: ubuntu-latest")
    expect(deploy_job).to include("environment: production")
    expect(deploy_job).to include('TF_IN_AUTOMATION: "true"')
    expect(deploy_job.scan("contents: read").size).to eq(1)
    expect(deploy_job.scan("id-token: write").size).to eq(1)
    # The deploy-prod concurrency lock lives on the caller stub only.
    expect(deploy_workflow).not_to include("concurrency:")
    expect(deploy_job).to include("fetch-depth: 0")
    # BL-023: bounded callee job, and the checkout deliberately keeps
    # default persisted credentials — the tip-guard's live
    # `git fetch origin` needs the token (the one carve-out from
    # persist-credentials: false, applied to the other five checkouts).
    expect(deploy_job).to include("timeout-minutes: 15")
    expect(deploy_workflow).not_to include("persist-credentials: false")
  end

  it "guards terraform-apply with a docs-aware tip check inside the deploy lock" do
    apply = deploy_job
    guard_at = apply.index("Check this SHA is still the deployable tip")
    plan_at = apply.index("Terraform plan")
    smoke_at = apply.index("Smoke test public hostname")

    expect(guard_at).to be < plan_at
    expect(apply).to include("git fetch --no-tags origin refs/heads/main:refs/remotes/origin/main")
    expect(apply).to include("git merge-base --is-ancestor")
    expect(apply).to include('echo "proceed=${proceed}" >> "$GITHUB_OUTPUT"')
    # Every step after the guard (auth, setup, init, plan, apply, smoke) is
    # skipped when superseded.
    expect(apply.scan("if: steps.tip-guard.outputs.proceed == 'true'").size).to eq(6)
    expect(apply.index("Terraform apply")).to be < smoke_at
    # The tip guard reuses the changes job's docs-only path list verbatim.
    expect(deploy_workflow.scan("*.md|docs/*|.github/*|.rubocop.yml|.editorconfig").size).to eq(1)
    expect(apply).to include("*.md|docs/*|.github/*|.rubocop.yml|.editorconfig")
  end

  it "smoke-tests /demo and /auth/login on the public hostname after apply" do
    smoke = step_slice(deploy_job, from: "Smoke test public hostname")

    expect(smoke).to include("oauth_redirect_uri")
    expect(smoke).to include("terraform/prod.tfvars")
    expect(smoke).to include("/demo")
    expect(smoke).to include("/auth/login")
    expect(smoke).to include('"${demo_code}" = "200"')
    expect(smoke).to include('"${login_code}" = "302"')
    expect(smoke).to include("seq 1 12")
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
    expect(deploy_workflow).to match(/service_account:\s+\$\{\{\s*vars\.GCP_TERRAFORM_SA\s*\}\}/)
    expect(deploy_workflow).to include("GCP_WIF_PROVIDER")
    expect(deploy_workflow).to include("terraform init -input=false -no-color")
  end
end
