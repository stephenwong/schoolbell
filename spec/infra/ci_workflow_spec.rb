# frozen_string_literal: true

require "spec_helper"
require_relative "../support/repo_file_helpers"

# Locks the BL-017 CI/CD contract: parallel CI jobs, buildx GHA layer caching,
# Trivy skip-on-exact-cache-hit, docs-only deploy skip, and cache keep-warm.
# Per ADR-021 (BL-020) Actions float by major version tag and jobs run on
# ubuntu-latest — pinning was deliberately removed; the only full-tag
# exception is trivy-action (no floating v0 exists upstream). Publish/deploy
# step contracts live in publish_workflow_spec.rb / deploy_workflow_spec.rb;
# this spec owns the caller triggers, stubs, and cross-file counts.
RSpec.describe "CI/CD workflow build speed (BL-017)" do
  include RepoFileHelpers

  let(:setup_buildx_action) { "docker/setup-buildx-action@v4" }
  let(:actions_cache) { "actions/cache@v6" }
  let(:tf_plugin_cache_dir) { "${{ github.workspace }}/.terraform-plugin-cache" }
  let(:tf_cache_key) { "${{ runner.os }}-terraform-${{ hashFiles('terraform/versions.tf') }}" }
  let(:publish_if) do
    "if: github.ref == 'refs/heads/main' && github.event_name == 'push' " \
      "&& needs.changes.outputs.docs_only != 'true'"
  end

  def workflow
    read_repo_file(".github/workflows/ci-cd.yml")
  end

  def deploy_workflow
    read_repo_file(".github/workflows/deploy-terraform.yml")
  end

  def workflow_union
    workflow_texts.join("\n")
  end

  it "floats every action by major version tag (ADR-021/BL-020), with only the trivy-action full-tag exception" do
    per_file = workflow_texts.map { |text| text.scan(/^\s+uses:\s*(\S+)/).flatten }
    action_refs = per_file.map { |refs| refs.reject { |ref| ref.start_with?("./") } }
    local_refs = per_file.flat_map { |refs| refs.select { |ref| ref.start_with?("./") } }
    refs = action_refs.flatten

    expect(local_refs).to eq(["./.github/workflows/publish-image.yml",
                              "./.github/workflows/deploy-terraform.yml"])
    expect(action_refs.map(&:size)).to eq([11, 7, 4])
    expect(refs.size).to eq(22)
    trivy_refs = refs.select { |ref| ref.start_with?("aquasecurity/trivy-action@") }
    expect(trivy_refs).to eq(["aquasecurity/trivy-action@v0.36.0"] * 2)
    refs.each do |ref|
      expect(ref).not_to match(/@[0-9a-f]{40}\z/), "#{ref} is still SHA-pinned"
      expect(ref).not_to match(/@(?:main|master)\z/), "#{ref} floats on a branch head"
    end
    (refs - trivy_refs).each do |ref|
      expect(ref).to match(/\A[^@\s]+@v\d+\z/), "#{ref} is not a floating major tag"
    end
    # setup-ruby floats via its v1 branch (no v1 tag exists upstream).
    expect(refs).to include("ruby/setup-ruby@v1")
  end

  it "runs every job on ubuntu-latest (ADR-021/BL-020)" do
    runners = workflow_union.scan(/runs-on:\s*(\S+)/).flatten

    expect(runners.size).to eq(7)
    expect(runners.uniq).to eq(["ubuntu-latest"])
    expect(workflow_union).not_to include("ubuntu-24.04")
  end

  it "runs the Firestore emulator specs that the full run skips" do
    expect(workflow).to include("docker compose up --detach --wait firestore")
    expect(workflow).to match(
      %r{FIRESTORE_EMULATOR_HOST: 127\.0\.0\.1:8085.*?rspec spec/store/firestore_rest_client_emulator_spec\.rb}m
    )
  end

  it "splits CI into parallel jobs that publish-image needs alongside changes" do
    %w[ruby-ci secrets-scan terraform-check changes keep-warm].each do |job|
      expect(workflow).to match(/^  #{job}:\s*$/), "missing #{job} job"
    end
    expect(workflow).to include("needs: [ruby-ci, secrets-scan, terraform-check, changes]")
  end

  it "gives each parallel CI job its own cancel-in-progress concurrency group" do
    %w[ruby secrets terraform].each do |lane|
      expect(workflow).to include("group: ci-#{lane}-${{ github.ref }}")
    end
    expect(workflow.scan("cancel-in-progress: true").size).to eq(3)
    # Deploy concurrency must stay non-cancelling (on the caller stub).
    expect(workflow).to include("group: deploy-prod")
    expect(workflow).to match(/group: deploy-prod\s*\n\s*cancel-in-progress: false/)
  end

  it "runs RuboCop parallel against a cached cache root" do
    expect(workflow).to include("bundle exec rubocop --parallel")
    expect(workflow).to include("RUBOCOP_CACHE_ROOT: ${{ github.workspace }}/.rubocop_cache")
    expect(workflow).to include(actions_cache)
    expect(workflow).to include("path: ${{ github.workspace }}/.rubocop_cache")
    expect(workflow).to include("rubocop-${{ hashFiles('Gemfile', '.rubocop.yml') }}")
  end

  it "gates the CI jobs to push/pull_request and keeps full-history checkouts where needed" do
    ci_if = "if: github.event_name == 'push' || github.event_name == 'pull_request'"
    expect(workflow.scan(ci_if).size).to eq(3)
    # secrets-scan (gitleaks full history) and changes (push diff) keep
    # history in the caller; terraform-apply (tip-guard ancestor check)
    # keeps it in the deploy callee.
    expect(workflow.scan("fetch-depth: 0").size).to eq(2)
    expect(workflow_union.scan("fetch-depth: 0").size).to eq(3)
    expect(job_section(text: workflow, job: "secrets-scan")).to include("fetch-depth: 0")
    expect(job_section(text: workflow, job: "changes")).to include("fetch-depth: 0")
    expect(job_section(text: deploy_workflow, job: "terraform-apply")).to include("fetch-depth: 0")
  end

  it "decides docs-only pushes fail-open-to-deploy in the changes job" do
    expect(workflow).to include(publish_if)
    expect(workflow).to match(/^  changes:\s*$/)
    expect(workflow).to include("docs_only: ${{ steps.docs.outputs.docs_only }}")
    expect(workflow).to include("docs_only=false")
    expect(workflow).to include("git diff --name-only")
    # Workflow/config-only paths never enter the runtime image (.dockerignore),
    # so they skip publish/deploy like docs. The tip guard reuses this list:
    # one copy in the caller (changes), one in the deploy callee (tip guard).
    docs_pattern = "*.md|docs/*|.github/*|.rubocop.yml|.editorconfig"
    expect(workflow.scan(docs_pattern).size).to eq(1)
    expect(workflow_union.scan(docs_pattern).size).to eq(2)
  end

  it "keeps the Docker cache warm twice-weekly without deploying" do
    expect(workflow).to include('cron: "0 6 * * 1,4"')
    expect(workflow).to include("workflow_dispatch:")
    expect(workflow).to include("if: github.event_name == 'schedule' || github.event_name == 'workflow_dispatch'")
    expect(workflow).to include("--output type=cacheonly")
    expect(workflow).to include("--cache-to type=gha,mode=max,ignore-error=true")
    expect(job_section(text: workflow, job: "keep-warm")).to include(setup_buildx_action)
  end

  it "caches Terraform providers identically in the check and apply jobs" do
    expect(workflow_union.scan("TF_PLUGIN_CACHE_DIR: #{tf_plugin_cache_dir}").size).to eq(2)
    expect(workflow_union.scan("path: #{tf_plugin_cache_dir}").size).to eq(2)
    expect(workflow_union.scan("key: #{tf_cache_key}").size).to eq(2)
    expect(workflow_union.scan('mkdir -p "$TF_PLUGIN_CACHE_DIR"').size).to eq(2)
    expect(workflow.scan("TF_PLUGIN_CACHE_DIR: #{tf_plugin_cache_dir}").size).to eq(1)
  end

  it "calls the reusable publish/deploy workflows from gating stubs with the permissions pair" do
    publish_stub = job_section(text: workflow, job: "publish-image")
    deploy_stub = job_section(text: workflow, job: "terraform-apply")

    expect(publish_stub).to include("name: Build and Push Container Image")
    expect(publish_stub).to include("needs: [ruby-ci, secrets-scan, terraform-check, changes]")
    expect(publish_stub).to include(publish_if)
    expect(publish_stub).to include("uses: ./.github/workflows/publish-image.yml")
    expect(publish_stub).not_to include("concurrency:")
    expect(publish_stub).not_to include("runs-on:")

    expect(deploy_stub).to include("name: Terraform Apply (Production)")
    expect(deploy_stub).to include("needs: publish-image")
    expect(deploy_stub).to include("if: github.ref == 'refs/heads/main' && github.event_name == 'push'")
    expect(deploy_stub).to include("uses: ./.github/workflows/deploy-terraform.yml")
    expect(deploy_stub).to match(/group: deploy-prod\s*\n\s*cancel-in-progress: false/)
    expect(deploy_stub).not_to include("runs-on:")

    # The permissions pair lives on both stubs and both callee jobs, and
    # nowhere else; environment: production lives on the callee jobs only.
    [publish_stub, deploy_stub].each do |stub|
      expect(stub.scan("contents: read").size).to eq(1)
      expect(stub.scan("id-token: write").size).to eq(1)
      expect(stub).not_to include("environment:")
      expect(stub).not_to include("secrets: inherit")
      # BL-023: timeout-minutes is not a supported caller-stub keyword;
      # the bounds live in the callee jobs (publish/deploy specs).
      expect(stub).not_to include("timeout-minutes:")
    end
    expect(workflow_union.scan("id-token: write").size).to eq(4)
    expect(workflow_union.scan("contents: read").size).to eq(5)
    expect(workflow_union.scan("environment: production").size).to eq(2)
    expect(workflow_union).not_to include("secrets: inherit")
  end

  it "bounds direct jobs with timeouts and drops persisted credentials (BL-023)" do
    # Defaults would allow a hung job to burn the 360-minute GitHub cap.
    expect(job_section(text: workflow, job: "ruby-ci")).to include("timeout-minutes: 10")
    expect(job_section(text: workflow, job: "secrets-scan")).to include("timeout-minutes: 10")
    expect(job_section(text: workflow, job: "terraform-check")).to include("timeout-minutes: 10")
    expect(job_section(text: workflow, job: "changes")).to include("timeout-minutes: 5")
    expect(job_section(text: workflow, job: "keep-warm")).to include("timeout-minutes: 15")
    # Five of the seven checkouts (all in this file) run no post-checkout
    # git network ops; the publish callee is the sixth. The deploy callee
    # keeps persisted credentials for its tip-guard git fetch. Bound
    # per-job (not just file-wide count) so a misplaced occurrence
    # cannot satisfy the count.
    %w[ruby-ci secrets-scan terraform-check changes keep-warm].each do |job|
      expect(job_section(text: workflow, job: job)).to include("persist-credentials: false"),
                                                       "missing persist-credentials: false in #{job}"
    end
    expect(workflow.scan("persist-credentials: false").size).to eq(5)
  end

  it "runs terraform fmt/init/validate in the caller terraform-check job" do
    check = job_section(text: workflow, job: "terraform-check")

    expect(check).to include("terraform fmt -check -recursive")
    expect(check).to include("terraform init -backend=false")
    expect(check).to include("terraform validate")
    expect(workflow).to include("publish-image")
  end

  it "contains no legacy inline deploy strings in any workflow file" do
    union = workflow_union

    [
      "aquasecurity/trivy-action@master",
      "vars.GCP_PROJECT_ID",
      "vars.GCP_REGION",
      "vars.AR_REPO",
      "gcloud run deploy",
      "--set-env-vars",
      "--set-secrets",
      "--allow-unauthenticated",
      "PROD_OAUTH_REDIRECT_URI",
      "GCP_RUNTIME_SA"
    ].each do |negative|
      expect(union).not_to include(negative)
    end
  end

  # ADR-021/BL-020 (2026-12-23): version surfaces float. These cross-cutting
  # assertions live here (not entrenched in the publish spec) because they
  # span the Dockerfile, compose file, Gemfile, and ignore rules together.
  it "floats the emulator image without a digest" do
    compose = read_repo_file("docker-compose.yml")

    expect(compose).to include("google-cloud-cli:emulators\n")
    expect(compose).not_to include("@sha256:")
  end

  it "floats the Docker base images without digests, a patch pin, or a frozen install" do
    dockerfile = read_repo_file("Dockerfile")
    builder_stage = dockerfile.split("AS runtime").first

    expect(dockerfile.scan(/^FROM ruby:4-slim AS /).size).to eq(2)
    expect(dockerfile).not_to include("@sha256:")
    expect(dockerfile).not_to include("frozen 1")
    expect(builder_stage).to include("COPY Gemfile ./")
    expect(builder_stage).not_to include("Gemfile.lock")
    expect(dockerfile).to include("COPY --from=builder /app/Gemfile.lock ./Gemfile.lock")
    # The builder lock must land before the context copy, and the host
    # lockfile is dockerignored so the context copy cannot overwrite it.
    expect(dockerfile.index("COPY --from=builder /app/Gemfile.lock"))
      .to be < dockerfile.index("COPY --chown=root:root . .")
    expect(read_repo_file(".dockerignore")).to include("\nGemfile.lock\n")
  end

  it "keeps only >= floors for Ruby, gems, and Terraform providers" do
    gemfile = read_repo_file("Gemfile")
    versions = read_repo_file("terraform/versions.tf")

    # The generated lockfile's RUBY VERSION stamp follows the running Ruby,
    # so the >= 4.0 floor stays truthful: CI (setup-ruby "4") and local devs
    # (selected via the exact .ruby-version dev pin below) stamp their real
    # 4.x, and Brakeman correctly flags only a genuinely old local Ruby
    # (CVE-2026-132825 affects <= 4.0.9) on the supported paths (CI, and
    # local with this .ruby-version present — Brakeman is the runtime
    # guard against a stale pin here). Build paths float regardless:
    # setup-ruby's explicit "4" input overrides .ruby-version in CI, and
    # the Dockerfile copies only the Gemfile.
    expect(gemfile).to include('ruby ">= 4.0"')
    expect(read_repo_file(".ruby-version")).to match(/\A4\.\d+\.\d+\n\z/)
    expect(gemfile).to include('gem "tzinfo", ">= 2.0"')
    expect(gemfile).not_to include('", "~> ')
    expect(versions.scan(/version\s*=\s*">= 8\.12"/).size).to eq(2)
    expect(versions).not_to include('"~> ')
  end

  it "does not pin terraform_version in any workflow" do
    expect(workflow_union).not_to include("terraform_version:")
  end

  it "aligns CI Ruby to the floating major 4" do
    expect(workflow).to include('ruby-version: "4"')
  end

  it "ignores the generated lockfiles and ships no Dependabot config" do
    gitignore = read_repo_file(".gitignore")

    expect(gitignore).to include("Gemfile.lock")
    expect(gitignore).to include("terraform/.terraform.lock.hcl")
    expect(File).not_to exist(File.expand_path("../../.github/dependabot.yml", __dir__))
  end
end
