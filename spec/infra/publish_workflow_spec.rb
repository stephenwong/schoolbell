# frozen_string_literal: true

require "spec_helper"
require_relative "../support/repo_file_helpers"

# Locks the reusable publish workflow (S9 split of ci-cd.yml): Trivy
# skip-on-exact-cache-hit, buildx GHA layer caching, late WIF auth, and
# prod.tfvars sed parsing. Caller gating/stubs live in ci_workflow_spec.rb.
RSpec.describe "Publish container image reusable workflow" do
  include RepoFileHelpers

  let(:trivy_action) { "aquasecurity/trivy-action@ed142fd0673e97e23eac54620cfb913e5ce36c25 # v0.36.0" }
  let(:setup_buildx_action) { "docker/setup-buildx-action@f87e5991a6d7451dcb8d9637bfbc97413f497069 # v4" }
  let(:trivy_cache_dir) { "${{ github.workspace }}/.trivy-cache" }

  def publish_workflow
    read_repo_file(".github/workflows/publish-image.yml")
  end

  def publish_job
    job_section(text: publish_workflow, job: "publish-image")
  end

  it "is a workflow_call reusable workflow with production environment and the permissions pair" do
    expect(publish_workflow).to match(/^on:\s*\n\s+workflow_call:/)
    expect(publish_job).to include("name: Build and Push Container Image")
    expect(publish_job).to include("runs-on: ubuntu-24.04")
    expect(publish_job).to include("environment: production")
    expect(publish_job).to include("IMAGE_TAG: ${{ github.sha }}")
    expect(publish_job.scan("contents: read").size).to eq(1)
    expect(publish_job.scan("id-token: write").size).to eq(1)
    # Gating (needs/if/concurrency) lives on the caller stub only.
    expect(publish_job).not_to include("needs.")
    expect(publish_workflow).not_to include("concurrency:")
  end

  it "skips DB updates only on an exact Trivy cache hit, with both scan steps otherwise identical" do
    # Daily bucket (BL-023): hourly keys churned ~1 GiB entries/day and
    # evicted the buildx layer cache via the repo cache quota. Accepted
    # tradeoff: worst-case DB age ~48h at the UTC boundary.
    expect(publish_workflow).to include("date=$(date -u +'%Y-%m-%d')")
    expect(publish_workflow).to include("id: trivy-cache")
    expect(publish_workflow).to include("key: trivy-db-${{ steps.trivy-date.outputs.date }}")
    expect(publish_workflow).to include("restore-keys: trivy-db-")
    expect(publish_workflow).to include("if: steps.trivy-cache.outputs.cache-hit == 'true'")
    expect(publish_workflow).to include("if: steps.trivy-cache.outputs.cache-hit != 'true'")
    expect(publish_workflow).to include('TRIVY_SKIP_DB_UPDATE: "true"')
    expect(publish_workflow).to include('TRIVY_SKIP_JAVA_DB_UPDATE: "true"')
    # The skip env is bound to the exact-hit step only, and both steps scan identically.
    hit_step = step_slice(publish_job, from: "Scan container image (Trivy, cached DB)",
                                       to: "Scan container image (Trivy, fresh DB)")
    fresh_step = step_slice(publish_job, from: "Scan container image (Trivy, fresh DB)",
                                         to: "Authenticate to Google Cloud (WIF)")
    expect(hit_step).to include('TRIVY_SKIP_DB_UPDATE: "true"')
    expect(fresh_step).not_to include("TRIVY_SKIP_DB_UPDATE")
    # The Java DB is never downloaded (BL-023): the sole JAR trigger
    # (concurrent_ruby.jar) is deleted in the Dockerfile builder cleanup,
    # so the skip is safe even on a total cache miss.
    expect(fresh_step).to include('TRIVY_SKIP_JAVA_DB_UPDATE: "true"')
    [hit_step, fresh_step].each do |step|
      expect(step).to include('TRIVY_SKIP_JAVA_DB_UPDATE: "true"')
      expect(step).to include("severity: HIGH,CRITICAL")
      expect(step).to include("vuln-type: os,library")
      expect(step).to include("ignore-unfixed: true")
      expect(step).to include('exit-code: "1"')
    end
    # Both scan steps carry the pinned action, the same cache dir, and cache: false.
    expect(publish_workflow.scan(trivy_action).size).to eq(2)
    expect(publish_workflow.scan("cache-dir: #{trivy_cache_dir}").size).to eq(2)
    expect(publish_workflow.scan('cache: "false"').size).to eq(2)
    # Scan (either step) still precedes and gates the push.
    expect(publish_workflow.index("Scan container image (Trivy")).to be < publish_workflow.index("docker push")
    expect(publish_workflow.scan('exit-code: "1"').size).to eq(2)
  end

  it "builds with buildx GHA layer caching that cannot fail the build" do
    expect(publish_workflow).to include(setup_buildx_action)
    expect(publish_workflow).to include("--cache-from type=gha,ignore-error=true")
    expect(publish_workflow).to include("--cache-to type=gha,mode=max,ignore-error=true")
    expect(publish_workflow).to include("--load .")
    expect(publish_job).to include(setup_buildx_action)
  end

  it "inspects the Bootsnap cache in the built image before scanning (BL-022 Gate 0, non-blocking)" do
    publish = publish_job
    build_at = publish.index("Build container image")
    inspect_at = publish.index("Inspect Bootsnap cache in built image")
    scan_at = publish.index("Scan container image (Trivy, cached DB)")

    expect(inspect_at).to be > build_at
    expect(inspect_at).to be < scan_at
    inspect_step = step_slice(publish, from: "Inspect Bootsnap cache in built image",
                                       to: "Scan container image (Trivy, cached DB)")
    expect(inspect_step).to include("continue-on-error: true")
    expect(inspect_step).to include("du -sh /app/tmp/cache/bootsnap")
    expect(inspect_step).to include("--user appuser")
    expect(inspect_step).to include("--env-file .env.example -e RACK_ENV=test")
    # The blanked run must start as root or its mv fails as appuser (the
    # precompiled cache is root-owned in the image).
    expect(inspect_step).to include("--user root")
    expect(inspect_step).to include("mv /app/tmp/cache/bootsnap /tmp/bootsnap-cache-off")
    expect(inspect_step).to include("runuser -u appuser")
    # The timed-require must actually interpolate (#{...}), not print source.
    timed_puts = "require_ms=\#{((Process.clock_gettime(Process::CLOCK_MONOTONIC)-t)*1000).round}"
    expect(inspect_step).to include(timed_puts)
    # continue-on-error is scoped to the inspection step, not the workflow.
    expect(publish_workflow.scan("continue-on-error: true").size).to eq(1)
  end

  it "authenticates publish WIF only after the build and scans, just before push" do
    publish = publish_job
    build_at = publish.index("Build container image")
    scan_at = publish.index("Scan container image (Trivy, fresh DB)")
    auth_at = publish.index("Authenticate to Google Cloud (WIF)")
    configure_at = publish.index("gcloud auth configure-docker")
    push_at = publish.index("Push container image")
    # BL-023: setup-gcloud installs AFTER auth (auth@v3 needs no gcloud
    # CLI); installing it first emitted a spurious not-authenticated
    # warning annotation on every publish.
    setup_gcloud_at = publish.index("Set up Cloud SDK")
    # BL-023: a restore-keys partial hit must never re-accrete a stale
    # Java DB into the saved daily entry.
    prune_at = publish.index("Prune Java DB from Trivy cache")

    expect(build_at).to be < scan_at
    expect(scan_at).to be < auth_at
    expect(auth_at).to be < setup_gcloud_at
    expect(setup_gcloud_at).to be < configure_at
    expect(configure_at).to be < push_at
    expect(prune_at).to be > publish.index("Cache Trivy DB")
    expect(prune_at).to be < build_at
    expect(publish).to include('rm -rf "${{ github.workspace }}/.trivy-cache/java-db"')
    # No GCP auth is needed (or present) while the image is building.
    build_to_scan = step_slice(publish, from: "Build container image",
                                        to: "Scan container image (Trivy, fresh DB)")
    expect(build_to_scan).not_to include("gcloud auth configure-docker")
  end

  it "loads production settings from prod.tfvars and pushes as the deploy SA via WIF" do
    expect(publish_workflow).to match(%r{sed -nE .*project_id.*terraform/prod\.tfvars})
    expect(publish_workflow).to match(%r{sed -nE .*region.*terraform/prod\.tfvars})
    expect(publish_workflow).to match(%r{sed -nE .*artifact_registry_repo.*terraform/prod\.tfvars})
    expect(publish_workflow).to match(/service_account:\s+\$\{\{\s*vars\.GCP_DEPLOY_SA\s*\}\}/)
    expect(publish_workflow).to include("GCP_WIF_PROVIDER")
    expect(publish_workflow).to include(trivy_action)
  end

  it "keeps credential and state files out of the local image" do
    dockerignore = read_repo_file(".dockerignore")
    gitignore = read_repo_file(".gitignore")

    ["gha-creds-*.json", "**/credentials.json", "**/*.pem", "**/*.key",
     "config/secrets.txt", "**/*.tfstate*", "**/tfplan", ".rubocop_cache/",
     # BL-023: the CI-restored Trivy cache (~3.5 GB unpacked) must never
     # enter the Docker build context / image.
     ".trivy-cache/"].each do |pattern|
      expect(dockerignore).to include(pattern), "missing #{pattern} in .dockerignore"
    end
    expect(gitignore).to include("gha-creds-*.json")
    expect(gitignore).to include(".trivy-cache/")
  end

  it "deletes jars and runs apt noninteractively in the builder stage (BL-023)" do
    builder_stage = read_repo_file("Dockerfile").split("AS runtime").first

    # Removes concurrent_ruby.jar, the sole Trivy Java DB trigger; MRI
    # never loads it (the require is on_jruby?-guarded).
    expect(builder_stage).to include('find /usr/local/bundle/gems/ -iname "*.jar" -delete')
    expect(builder_stage).to include("DEBIAN_FRONTEND=noninteractive apt-get install")
  end

  it "bounds the publish job and does not persist checkout credentials (BL-023)" do
    expect(publish_job).to include("timeout-minutes: 20")
    checkout = step_slice(publish_job, from: "Checkout repository",
                                       to: "Load production settings from Terraform")
    expect(checkout).to include("persist-credentials: false")
  end

  it "does not apt-get upgrade the runtime image at build time" do
    runtime_stage = read_repo_file("Dockerfile").split("AS runtime").last

    expect(runtime_stage).not_to include("apt-get upgrade")
    expect(runtime_stage).to include("tzdata")
  end
end
