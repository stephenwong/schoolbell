# frozen_string_literal: true

require "spec_helper"
require_relative "../support/repo_file_helpers"

# Locks the BL-017 CI/CD contract: parallel CI jobs, Trivy skip-on-exact-cache-hit
# and docs-only deploy skip (its scripts are run in docs_only_push_spec.rb).
# Per ADR-021 (BL-020) Actions float by major version tag and jobs run on
# ubuntu-latest — pinning was deliberately removed; the only full-tag
# exception is trivy-action (no floating v0 exists upstream). Publish/deploy
# step contracts live in publish_workflow_spec.rb / deploy_workflow_spec.rb;
# this spec owns the job rules and the version rules.
RSpec.describe "CI/CD workflow build speed (BL-017)" do
  include RepoFileHelpers

  def workflow
    read_repo_file(".github/workflows/ci-cd.yml")
  end

  def workflow_union
    workflow_texts.join("\n")
  end

  def uses
    workflow_texts.flat_map { |text| text.scan(/^\s+(?:- )?uses:\s*(\S+)/).flatten }
  end

  # Latest versions over pinning (ADR-021). Each row is a file and what it must not say.
  it "pins no versions" do
    workflows = workflow_union
    dockerfile = read_repo_file("Dockerfile")
    gemfile = read_repo_file("Gemfile")
    versions = read_repo_file("terraform/versions.tf")
    forbidden = {
      "actions pinned to a commit" => [workflows, /@[0-9a-f]{40}\b/],
      "actions on a branch" => [workflows, /@(?:main|master)\b/],
      "a Terraform version" => [workflows, /terraform_version:/],
      "kept Docker layers or providers" => [workflows, /type=gha|buildx|schedule:|TF_PLUGIN_CACHE_DIR/],
      "an image digest" => [dockerfile + read_repo_file("docker-compose.yml"), /@sha256:/],
      "a frozen install" => [dockerfile, /frozen 1/],
      "a base image other than ruby:4-slim" => [dockerfile, /^FROM (?!ruby:4-slim )\S+/],
      "a gem held below a version" => [gemfile, /~>/],
      "a provider held below a version" => [versions, /~>/]
    }
    required = {
      "CI runs Ruby 4" => [workflows, /ruby-version: "4"$/],
      "the emulator image floats" => [read_repo_file("docker-compose.yml"), /google-cloud-cli:emulators$/],
      "the Gemfile's Ruby floor" => [gemfile, /^ruby ">= 4\.0"$/],
      "the tzinfo floor" => [gemfile, /^gem "tzinfo", ">= 2\.0"/],
      # An exact patch for developers: CI and the image choose their own.
      ".ruby-version names one patch" => [read_repo_file(".ruby-version"), /\A4\.\d+\.\d+\n\z/],
      "Gemfile.lock stays out of Git" => [read_repo_file(".gitignore"), /^Gemfile\.lock$/],
      "the provider lock stays out of Git" => [read_repo_file(".gitignore"), %r{^terraform/\.terraform\.lock\.hcl$}]
    }

    expect(forbidden.transform_values { |(text, pattern)| text.scan(pattern) })
      .to eq(forbidden.transform_values { [] })
    expect(required.reject { |_, (text, pattern)| text.match?(pattern) }.keys).to eq([])
    expect(versions.scan(/version\s*=\s*">= 8\.12"/).size).to eq(2)
    expect(File).not_to exist(File.expand_path("../../.github/dependabot.yml", __dir__))
    # Actions float on a major tag. Trivy has none to float on, so it names a full one.
    local, remote = uses.partition { |ref| ref.start_with?("./") }
    expect(local).to eq(%w[./.github/workflows/publish-image.yml ./.github/workflows/deploy-terraform.yml])
    expect(remote.grep_v(/\A[^@]+@v\d+\z/).grep_v(%r{\Aaquasecurity/trivy-action@v\d+\.\d+\.\d+\z})).to eq([])
    expect(workflow_jobs.values.filter_map { |job| job["runs-on"] }.uniq).to eq(["ubuntu-latest"])
  end

  it "builds the image from fresh gems, without jars and with time zone data" do
    dockerfile = read_repo_file("Dockerfile")
    builder, runtime = dockerfile.split("AS runtime")

    expect(builder).to include("COPY Gemfile ./")
    expect(builder).not_to include("Gemfile.lock")
    # The lock the build made lands first, and the copy of the checkout can't replace it.
    expect(dockerfile.index("COPY --from=builder /app/Gemfile.lock ./Gemfile.lock"))
      .to be < dockerfile.index("COPY --chown=root:root . .")
    expect(read_repo_file(".dockerignore")).to include("\nGemfile.lock\n")
    # concurrent_ruby.jar would make Trivy download its Java database (BL-023).
    expect(builder).to include('find /usr/local/bundle/gems/ -iname "*.jar" -delete')
    expect(runtime).to include("tzdata")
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
    jobs = workflow_jobs
    expect(jobs.dig("terraform-apply caller", "concurrency"))
      .to eq("group" => "deploy-prod", "cancel-in-progress" => false, "queue" => "max")
    expect(jobs.fetch("publish-image caller")).not_to include("concurrency")
  end
end
