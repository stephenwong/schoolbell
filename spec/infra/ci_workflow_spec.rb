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

  def workflow
    read_repo_file(".github/workflows/ci-cd.yml")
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

  it "keeps every check in CI, and none of them optional" do
    jobs = workflow_jobs
    steps = %w[ruby-ci secrets-scan terraform-check].flat_map { |name| jobs.fetch(name)["steps"] }
    commands = steps.filter_map { |step| step["run"] || step["uses"] }.join("\n")

    ["bundle exec rubocop", "bundle exec brakeman", "bundle exec bundler-audit check",
     "bundle exec rspec --exclude-pattern", "terraform fmt -check -recursive", "terraform validate",
     "gitleaks/gitleaks-action@"].each { |check| expect(commands).to include(check) }
    expect(steps.flat_map(&:keys)).not_to include("continue-on-error")
    expect(jobs.values.flat_map(&:keys)).not_to include("continue-on-error")
    # Deploys go through Terraform, whose account could also do this by hand.
    expect(workflow_union).not_to include("gcloud run deploy")
  end

  it "bounds every job, and keeps sign-in details and history only where they are needed" do
    with_steps = workflow_jobs.select { |_, job| job["steps"] }
    checkouts = with_steps.transform_values do |job|
      job["steps"].select { |step| step["uses"].to_s.start_with?("actions/checkout@") }
                  .map { |step| step.fetch("with", {}).slice("fetch-depth", "persist-credentials") }
    end
    bare = { "persist-credentials" => false }
    full = { "fetch-depth" => 0, "persist-credentials" => false }

    # A new job needs a row here, with a time limit: the default is six hours.
    expect(with_steps.transform_values { |job| job["timeout-minutes"] })
      .to eq("ruby-ci" => 10, "secrets-scan" => 10, "terraform-check" => 10, "changes" => 5,
             "publish-image" => 20, "terraform-apply" => 15)
    expect(checkouts).to eq(
      "ruby-ci" => [bare], "secrets-scan" => [full], "terraform-check" => [bare], "changes" => [full],
      "publish-image" => [bare],
      # Its tip check fetches main, so it keeps the sign-in.
      "terraform-apply" => [{ "fetch-depth" => 0 }]
    )
  end

  it "lets only the publish and deploy jobs sign in to Google, and only for a push to main that passed" do
    jobs = workflow_jobs
    signs_in = { "contents" => "read", "id-token" => "write" }
    ci_events = "github.event_name == 'push' || github.event_name == 'pull_request'"
    on_main = "github.ref == 'refs/heads/main' && github.event_name == 'push'"

    expect(%w[ci-cd.yml publish-image.yml deploy-terraform.yml].map { |file| workflow_yaml(file)["permissions"] })
      .to eq([{ "contents" => "read" }, nil, nil])
    expect(jobs.transform_values { |job| job["permissions"] }.compact).to eq(
      "changes" => { "contents" => "read", "actions" => "read" },
      "publish-image caller" => signs_in, "terraform-apply caller" => signs_in,
      "publish-image" => signs_in, "terraform-apply" => signs_in
    )
    expect(jobs.transform_values { |job| job.values_at("needs", "if") }.slice(
             "ruby-ci", "secrets-scan", "terraform-check", "changes", "publish-image caller", "terraform-apply caller"
           )).to eq(
             "ruby-ci" => [nil, ci_events], "secrets-scan" => [nil, ci_events], "terraform-check" => [nil, ci_events],
             "changes" => [nil, "github.event_name == 'push'"],
             "publish-image caller" => [%w[ruby-ci secrets-scan terraform-check changes],
                                        "#{on_main} && needs.changes.outputs.docs_only != 'true'"],
             "terraform-apply caller" => ["publish-image", on_main]
           )
    expect(jobs.dig("changes", "outputs", "docs_only")).to eq("${{ steps.docs.outputs.docs_only }}")
    expect(jobs.values_at("publish-image", "terraform-apply").map { |job| job["environment"] })
      .to eq(%w[production production])
    expect(jobs.dig("publish-image", "env", "IMAGE_TAG")).to eq("${{ github.sha }}")
    expect(jobs.dig("terraform-apply", "env", "TF_IN_AUTOMATION")).to eq("true")
    accounts = jobs.transform_values do |job|
      job.fetch("steps", []).select { |step| step["uses"].to_s.start_with?("google-github-actions/auth@") }
         .map { |step| step["with"].values_at("workload_identity_provider", "service_account") }
    end
    expect(accounts.reject { |_, signed_in| signed_in.empty? }).to eq(
      "publish-image" => [["${{ vars.GCP_WIF_PROVIDER }}", "${{ vars.GCP_DEPLOY_SA }}"]],
      "terraform-apply" => [["${{ vars.GCP_WIF_PROVIDER }}", "${{ vars.GCP_TERRAFORM_SA }}"]]
    )
    expect(jobs.values.filter_map { |job| job["secrets"] }).to eq([])
    # The deploy lock lives on the calling job.
    expect(%w[publish-image.yml deploy-terraform.yml].map { |file| workflow_yaml(file) })
      .to all(satisfy do |called|
        !called.key?("concurrency") && called["jobs"].values.none? { |job| job["concurrency"] }
      end)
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

  it "cancels older checks on the same pull request, but never on another push" do
    %w[ruby secrets terraform].each do |lane|
      expect(workflow).to include("group: ci-#{lane}-${{ github.event.pull_request.number || github.run_id }}")
    end
    expect(workflow.scan("cancel-in-progress: true").size).to eq(3)
  end

  it "never cancels a deploy, or drops one that is waiting" do
    expect(workflow).to match(/group: deploy-prod\s*\n\s*cancel-in-progress: false\s*\n\s*queue: max\n/)
  end

  it "keeps no Docker layers or Terraform providers between builds (ADR-021)" do
    # Kept layers would hold back new gems and system packages, and Terraform
    # ignores kept providers when there is no lock file.
    expect(workflow_union).not_to match(/type=gha|buildx|schedule:|TF_PLUGIN_CACHE_DIR/)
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
