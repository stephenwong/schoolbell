# frozen_string_literal: true

require "spec_helper"
require_relative "../support/repo_file_helpers"

# Locks the reusable publish workflow (S9 split of ci-cd.yml): Trivy
# skip-on-exact-cache-hit, late WIF auth, and prod.tfvars sed parsing. Caller
# gating/stubs live in ci_workflow_spec.rb.
RSpec.describe "Publish container image reusable workflow" do
  include RepoFileHelpers

  let(:trivy_action) { "aquasecurity/trivy-action@v0.36.0" }
  let(:trivy_cache_dir) { "${{ github.workspace }}/.trivy-cache" }

  def steps
    workflow_yaml("publish-image.yml").dig("jobs", "publish-image", "steps")
  end

  def step(name)
    steps.find { |candidate| candidate["name"] == name } || raise("no step #{name}")
  end

  it "skips DB updates only on an exact Trivy cache hit, with both scan steps otherwise identical" do
    # Daily bucket (BL-023): hourly keys filled the repo cache quota with
    # ~1 GiB entries. Accepted tradeoff: worst-case DB age ~48h at the UTC
    # boundary.
    expect(step("Get current date (UTC)")["run"]).to include("date=$(date -u +'%Y-%m-%d')")
    expect(step("Cache Trivy DB")).to include("id" => "trivy-cache")
    expect(step("Cache Trivy DB")["with"]).to include(
      "key" => "trivy-db-${{ steps.trivy-date.outputs.date }}", "restore-keys" => "trivy-db-"
    )
    cached = step("Scan container image (Trivy, cached DB)")
    fresh = step("Scan container image (Trivy, fresh DB)")

    expect([cached["if"], fresh["if"]]).to eq(["steps.trivy-cache.outputs.cache-hit == 'true'",
                                               "steps.trivy-cache.outputs.cache-hit != 'true'"])
    # The Java DB is never downloaded (BL-023): the sole JAR trigger
    # (concurrent_ruby.jar) is deleted in the Dockerfile builder cleanup.
    expect(fresh["env"]).to eq("TRIVY_SKIP_JAVA_DB_UPDATE" => "true")
    expect(cached["env"]).to eq("TRIVY_SKIP_DB_UPDATE" => "true", "TRIVY_SKIP_JAVA_DB_UPDATE" => "true")
    scans = steps.select { |candidate| candidate["uses"].to_s.start_with?("aquasecurity/trivy-action@") }
    expect(scans).to eq([cached, fresh])
    expect(scans.map { |scan| scan["uses"] }).to eq([trivy_action] * 2)
    settings = {
      "image-ref" => "${{ env.IMAGE }}", "format" => "table", "exit-code" => "1", "ignore-unfixed" => true,
      "vuln-type" => "os,library", "severity" => "HIGH,CRITICAL", "cache-dir" => trivy_cache_dir, "cache" => "false"
    }
    expect(scans.map { |scan| scan["with"] }).to eq([settings, settings])
    expect(scans.flat_map(&:keys)).not_to include("continue-on-error")
  end

  it "authenticates publish WIF only after the build and scans, just before push" do
    order = ["Cache Trivy DB",
             # BL-023: a restore-keys partial hit must never re-accrete a stale Java DB.
             "Prune Java DB from Trivy cache",
             "Build container image",
             "Scan container image (Trivy, cached DB)", "Scan container image (Trivy, fresh DB)",
             # No Google sign-in while the image is building.
             "Authenticate to Google Cloud (WIF)",
             # BL-023: installing gcloud before auth gave a false warning on every publish.
             "Set up Cloud SDK", "Configure Docker for Artifact Registry", "Push container image"]

    expect(steps.map { |candidate| candidate["name"] } & order).to eq(order)
    expect(step("Prune Java DB from Trivy cache")["run"])
      .to include('rm -rf "${{ github.workspace }}/.trivy-cache/java-db"')
    signing_in = steps.select { |candidate| candidate.to_s.match?(%r{google-github-actions/auth@|gcloud auth}) }
    expect(signing_in.map { |candidate| candidate["name"] })
      .to eq(["Authenticate to Google Cloud (WIF)", "Configure Docker for Artifact Registry"])
  end

  it "loads production settings from prod.tfvars" do
    load = step("Load production settings from Terraform")["run"]

    %w[project_id region artifact_registry_repo].each do |setting|
      expect(load).to match(%r{sed -nE .*#{setting}.*terraform/prod\.tfvars})
    end
  end

  it "keeps credential and state files out of the local image" do
    dockerignore = read_repo_file(".dockerignore")
    gitignore = read_repo_file(".gitignore")

    ["**/.env*", ".claude/", "gha-creds-*.json", "**/credentials.json", "**/*.pem", "**/*.key",
     "config/secrets.txt", "**/*.tfstate*", "**/tfplan", ".rubocop_cache/",
     # BL-023: the CI-restored Trivy cache (~3.5 GB unpacked) must never
     # enter the Docker build context / image.
     ".trivy-cache/"].each do |pattern|
      expect(dockerignore).to include(pattern), "missing #{pattern} in .dockerignore"
    end
    expect(gitignore).to include("gha-creds-*.json")
    expect(gitignore).to include(".trivy-cache/")
    expect(gitignore).to include("config/secrets.txt")
  end

  it "deletes jars and runs apt noninteractively in the builder stage (BL-023)" do
    builder_stage = read_repo_file("Dockerfile").split("AS runtime").first

    # Removes concurrent_ruby.jar, the sole Trivy Java DB trigger; MRI
    # never loads it (the require is on_jruby?-guarded).
    expect(builder_stage).to include('find /usr/local/bundle/gems/ -iname "*.jar" -delete')
    expect(builder_stage).to include("DEBIAN_FRONTEND=noninteractive apt-get install")
  end

  it "does not apt-get upgrade the runtime image at build time" do
    runtime_stage = read_repo_file("Dockerfile").split("AS runtime").last

    expect(runtime_stage).not_to include("apt-get upgrade")
    expect(runtime_stage).to include("tzdata")
  end
end
