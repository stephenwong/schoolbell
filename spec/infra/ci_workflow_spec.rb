# frozen_string_literal: true

require "spec_helper"
require_relative "../support/repo_file_helpers"

# Locks the BL-017 CI/CD contract: parallel CI jobs, Trivy skip-on-exact-cache-hit
# and docs-only deploy skip (its scripts are run in docs_only_push_spec.rb).
# Per ADR-021 (BL-020) Actions float by major version tag and jobs run on
# ubuntu-latest — pinning was deliberately removed; the only full-tag
# exception is trivy-action (no floating v0 exists upstream). Publish/deploy
# step contracts live in publish_workflow_spec.rb / deploy_workflow_spec.rb;
# this spec owns the caller triggers, stubs, and cross-file counts.
RSpec.describe "CI/CD workflow build speed (BL-017)" do
  include RepoFileHelpers

  let(:actions_cache) { "actions/cache@v6" }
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
    expect(action_refs.map(&:size)).to eq([8, 6, 3])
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

  it "runs every spec before anything is published" do
    parsed = YAML.safe_load(workflow, aliases: true)
    job = parsed.dig("jobs", "ruby-ci")
    # The browser step runs this file too, so CI notices if either step is removed.
    commands = ["bundle exec rspec --exclude-pattern 'spec/browser/**/*_spec.rb'",
                "ls -S spec/browser/*_spec.rb spec/infra/ci_workflow_spec.rb | " \
                "xargs -P 4 -n 1 bundle exec rspec --profile 3"]
    steps = job["steps"].select { |step| commands.include?(step["run"]) }

    expect(steps.map { |step| step["run"] }).to eq(commands)
    # Otherwise a deploy could go ahead after a failed or skipped step.
    expect(job.keys).not_to include("continue-on-error")
    expect(steps.flat_map(&:keys)).not_to include("continue-on-error", "if")
    # The first step is the only one that checks coverage, so nothing may switch that off.
    settings = [parsed, job, steps.first].filter_map { |level| level["env"] }
    expect(settings.flat_map(&:keys)).not_to include("SKIP_COVERAGE_MINIMUM")
    # The browser command does not look in subfolders, and the other one leaves them out.
    expect(Dir.glob(File.expand_path("../browser/*/**/*_spec.rb", __dir__))).to eq([])
  end

  it "runs every job on ubuntu-latest (ADR-021/BL-020)" do
    runners = workflow_union.scan(/runs-on:\s*(\S+)/).flatten

    expect(runners.size).to eq(6)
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
    %w[ruby-ci secrets-scan terraform-check changes].each do |job|
      expect(workflow).to match(/^  #{job}:\s*$/), "missing #{job} job"
    end
    expect(workflow).to include("needs: [ruby-ci, secrets-scan, terraform-check, changes]")
  end

  it "cancels older checks on the same pull request, but never on another push" do
    %w[ruby secrets terraform].each do |lane|
      expect(workflow).to include("group: ci-#{lane}-${{ github.event.pull_request.number || github.run_id }}")
    end
    expect(workflow.scan("cancel-in-progress: true").size).to eq(3)
  end

  it "never cancels a deploy, or drops one that is waiting" do
    expect(workflow).to match(/group: deploy-prod\s*\n\s*cancel-in-progress: false\s*\n\s*queue: max\n/)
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
    # secrets-scan (gitleaks reads the pushed commits) and changes (push
    # diff) keep history in the caller; terraform-apply (tip-guard ancestor
    # check) keeps it in the deploy callee.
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
    expect(job_section(text: workflow, job: "changes")).to include("actions: read")
    # Workflow/config-only paths never enter the runtime image (.dockerignore),
    # so they skip publish/deploy like docs. The tip guard reuses this list:
    # one copy in the caller (changes), one in the deploy callee (tip guard).
    docs_pattern = "*.md|docs/*|.github/*|.rubocop.yml|.editorconfig"
    expect(workflow.scan(docs_pattern).size).to eq(1)
    expect(workflow_union.scan(docs_pattern).size).to eq(2)
  end

  it "keeps no Docker layers or Terraform providers between builds (ADR-021)" do
    # Kept layers would hold back new gems and system packages, and Terraform
    # ignores kept providers when there is no lock file.
    expect(workflow_union).not_to match(/type=gha|buildx|schedule:|TF_PLUGIN_CACHE_DIR/)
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
    expect(workflow_union.scan("contents: read").size).to eq(6)
    expect(workflow_union.scan("environment: production").size).to eq(2)
    expect(workflow_union).not_to include("secrets: inherit")
  end

  it "bounds direct jobs with timeouts and drops persisted credentials (BL-023)" do
    # Defaults would allow a hung job to burn the 360-minute GitHub cap.
    expect(job_section(text: workflow, job: "ruby-ci")).to include("timeout-minutes: 10")
    expect(job_section(text: workflow, job: "secrets-scan")).to include("timeout-minutes: 10")
    expect(job_section(text: workflow, job: "terraform-check")).to include("timeout-minutes: 10")
    expect(job_section(text: workflow, job: "changes")).to include("timeout-minutes: 5")
    # Four of the six checkouts (all in this file) run no post-checkout
    # git network ops; the publish callee is the fifth. The deploy callee
    # keeps persisted credentials for its tip-guard git fetch. Bound
    # per-job (not just file-wide count) so a misplaced occurrence
    # cannot satisfy the count.
    %w[ruby-ci secrets-scan terraform-check changes].each do |job|
      expect(job_section(text: workflow, job: job)).to include("persist-credentials: false"),
                                                       "missing persist-credentials: false in #{job}"
    end
    expect(workflow.scan("persist-credentials: false").size).to eq(4)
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
