# frozen_string_literal: true

require "spec_helper"

# Locks the BL-017 CI/CD contract: parallel CI jobs, buildx GHA layer caching,
# Trivy skip-on-exact-cache-hit, docs-only deploy skip, cache keep-warm, and
# runner/cache pinning. Actions are SHA-pinned (with version comments) so a
# moved upstream tag cannot run inside the OIDC-bearing jobs. Complements
# terraform_spec.rb's deploy invariants, which this workflow evolution must
# preserve.
RSpec.describe "CI/CD workflow build speed (BL-017)" do
  let(:trivy_action) { "aquasecurity/trivy-action@ed142fd0673e97e23eac54620cfb913e5ce36c25 # v0.36.0" }
  let(:setup_buildx_action) { "docker/setup-buildx-action@f87e5991a6d7451dcb8d9637bfbc97413f497069 # v4" }
  let(:actions_cache) { "actions/cache@55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6" }
  let(:tf_plugin_cache_dir) { "${{ github.workspace }}/.terraform-plugin-cache" }
  let(:tf_cache_key) { "${{ runner.os }}-terraform-${{ hashFiles('terraform/.terraform.lock.hcl') }}" }
  let(:trivy_cache_dir) { "${{ github.workspace }}/.trivy-cache" }
  let(:publish_if) do
    "if: github.ref == 'refs/heads/main' && github.event_name == 'push' " \
      "&& needs.changes.outputs.docs_only != 'true'"
  end

  def read_repo_file(path)
    File.read(File.expand_path("../../#{path}", __dir__))
  end

  def workflow
    read_repo_file(".github/workflows/ci-cd.yml")
  end

  def job_section(job)
    workflow[/^  #{job}:\n(.*?)(?=^  \S|\z)/m, 1].to_s
  end

  it "SHA-pins every action with a version comment, never a floating tag" do
    refs = workflow.scan(/uses:\s*(\S+)\s+#\s*(v\S+)/).map(&:first)

    expect(workflow.scan(/^\s+uses:/).size).to eq(22)
    expect(refs.size).to eq(22)
    refs.each do |ref|
      expect(ref).to match(/\A[^@\s]+@[0-9a-f]{40}\z/), "#{ref} is not SHA-pinned"
    end
    expect(workflow).not_to match(/uses:\s*\S+@v\d/)
  end

  it "pins every job to ubuntu-24.04" do
    runners = workflow.scan(/runs-on:\s*(\S+)/).flatten.uniq

    expect(runners).to eq(["ubuntu-24.04"])
    expect(workflow).not_to include("ubuntu-latest")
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
    # Deploy concurrency must stay non-cancelling.
    expect(workflow).to include("group: deploy-prod")
    expect(workflow).to match(/group: deploy-prod\s*\n\s*cancel-in-progress: false/)
  end

  it "runs RuboCop parallel against a cached cache root" do
    expect(workflow).to include("bundle exec rubocop --parallel")
    expect(workflow).to include("RUBOCOP_CACHE_ROOT: ${{ github.workspace }}/.rubocop_cache")
    expect(workflow).to include(actions_cache)
    expect(workflow).to include("path: ${{ github.workspace }}/.rubocop_cache")
    expect(workflow).to include("rubocop-${{ hashFiles('Gemfile.lock', '.rubocop.yml') }}")
  end

  it "gates the CI jobs to push/pull_request and keeps full-history checkouts where needed" do
    ci_if = "if: github.event_name == 'push' || github.event_name == 'pull_request'"
    expect(workflow.scan(ci_if).size).to eq(3)
    # secrets-scan (gitleaks full history), changes (push diff), and
    # terraform-apply (tip-guard ancestor check) need history.
    expect(workflow.scan("fetch-depth: 0").size).to eq(3)
    expect(job_section("secrets-scan")).to include("fetch-depth: 0")
    expect(job_section("changes")).to include("fetch-depth: 0")
    expect(job_section("terraform-apply")).to include("fetch-depth: 0")
  end

  it "skips DB updates only on an exact Trivy cache hit, with both scan steps otherwise identical" do
    # Hourly bucket: a same-day second publish must not reuse a stale DB.
    expect(workflow).to include("date=$(date -u +'%Y-%m-%d-%H')")
    expect(workflow).to include("id: trivy-cache")
    expect(workflow).to include("key: trivy-db-${{ steps.trivy-date.outputs.date }}")
    expect(workflow).to include("restore-keys: trivy-db-")
    expect(workflow).to include("if: steps.trivy-cache.outputs.cache-hit == 'true'")
    expect(workflow).to include("if: steps.trivy-cache.outputs.cache-hit != 'true'")
    expect(workflow).to include('TRIVY_SKIP_DB_UPDATE: "true"')
    expect(workflow).to include('TRIVY_SKIP_JAVA_DB_UPDATE: "true"')
    # The skip env is bound to the exact-hit step only, and both steps scan identically.
    publish = job_section("publish-image")
    hit_at = publish.index("Scan container image (Trivy, cached DB)")
    fresh_at = publish.index("Scan container image (Trivy, fresh DB)")
    push_at = publish.index("Push container image")
    hit_step = publish[hit_at...fresh_at].to_s
    fresh_step = publish[fresh_at...push_at].to_s
    expect(hit_step).to include('TRIVY_SKIP_DB_UPDATE: "true"')
    expect(fresh_step).not_to include("TRIVY_SKIP_DB_UPDATE")
    [hit_step, fresh_step].each do |step|
      expect(step).to include("severity: HIGH,CRITICAL")
      expect(step).to include("vuln-type: os,library")
      expect(step).to include("ignore-unfixed: true")
      expect(step).to include('exit-code: "1"')
    end
    # Both scan steps carry the pinned action, the same cache dir, and cache: false.
    expect(workflow.scan(trivy_action).size).to eq(2)
    expect(workflow.scan("cache-dir: #{trivy_cache_dir}").size).to eq(2)
    expect(workflow.scan('cache: "false"').size).to eq(2)
    # Scan (either step) still precedes and gates the push.
    expect(workflow.index("Scan container image (Trivy")).to be < workflow.index("docker push")
    expect(workflow.scan('exit-code: "1"').size).to eq(2)
  end

  it "builds with buildx GHA layer caching that cannot fail the build" do
    expect(workflow).to include(setup_buildx_action)
    expect(workflow).to include("--cache-from type=gha,ignore-error=true")
    expect(workflow).to include("--cache-to type=gha,mode=max,ignore-error=true")
    expect(workflow).to include("--load .")
    # Both the publish and keep-warm jobs set up buildx themselves.
    expect(job_section("publish-image")).to include(setup_buildx_action)
    expect(job_section("keep-warm")).to include(setup_buildx_action)
  end

  it "decides docs-only pushes fail-open-to-deploy in the changes job" do
    expect(workflow).to include(publish_if)
    expect(workflow).to match(/^  changes:\s*$/)
    expect(workflow).to include("docs_only: ${{ steps.docs.outputs.docs_only }}")
    expect(workflow).to include("docs_only=false")
    expect(workflow).to include("git diff --name-only")
    # Workflow/config-only paths never enter the runtime image (.dockerignore),
    # so they skip publish/deploy like docs. The tip guard reuses this list.
    expect(workflow).to include("*.md|docs/*|.github/*|.rubocop.yml|.editorconfig")
    expect(workflow.scan("*.md|docs/*|.github/*|.rubocop.yml|.editorconfig").size).to eq(2)
  end

  it "authenticates publish WIF only after the build and scans, just before push" do
    publish = job_section("publish-image")
    build_at = publish.index("Build container image")
    scan_at = publish.index("Scan container image (Trivy, fresh DB)")
    auth_at = publish.index("Authenticate to Google Cloud (WIF)")
    configure_at = publish.index("gcloud auth configure-docker")
    push_at = publish.index("Push container image")

    expect(build_at).to be < scan_at
    expect(scan_at).to be < auth_at
    expect(auth_at).to be < configure_at
    expect(configure_at).to be < push_at
    # No GCP auth is needed (or present) while the image is building.
    expect(publish[build_at...scan_at]).not_to include("gcloud auth configure-docker")
  end

  it "guards terraform-apply with a docs-aware tip check inside the deploy lock" do
    apply = job_section("terraform-apply")
    guard_at = apply.index("Check this SHA is still the deployable tip")
    plan_at = apply.index("Terraform plan")
    smoke_at = apply.index("Smoke test public hostname")

    expect(guard_at).to be < plan_at
    expect(apply).to include("git fetch --no-tags origin refs/heads/main:refs/remotes/origin/main")
    expect(apply).to include("git merge-base --is-ancestor")
    expect(apply).to include('echo "proceed=${proceed}" >> "$GITHUB_OUTPUT"')
    # Every step after the guard (cache, auth, setup, init, plan, apply,
    # smoke) is skipped when superseded.
    expect(apply.scan("if: steps.tip-guard.outputs.proceed == 'true'").size).to eq(7)
    expect(apply.index("Terraform apply")).to be < smoke_at
    expect(workflow).to match(/group: deploy-prod\s*\n\s*cancel-in-progress: false/)
  end

  it "smoke-tests /demo and /auth/login on the public hostname after apply" do
    apply = job_section("terraform-apply")
    smoke = apply[apply.index("Smoke test public hostname")..].to_s

    expect(smoke).to include("oauth_redirect_uri")
    expect(smoke).to include("terraform/prod.tfvars")
    expect(smoke).to include("/demo")
    expect(smoke).to include("/auth/login")
    expect(smoke).to include('"${demo_code}" = "200"')
    expect(smoke).to include('"${login_code}" = "302"')
    expect(smoke).to include("seq 1 12")
    expect(smoke).not_to include("/healthz")
  end

  it "keeps credential and state files out of the local image and pins the emulator" do
    dockerignore = read_repo_file(".dockerignore")
    gitignore = read_repo_file(".gitignore")
    compose = read_repo_file("docker-compose.yml")

    ["gha-creds-*.json", "**/credentials.json", "**/*.pem", "**/*.key",
     "config/secrets.txt", "**/*.tfstate*", "**/tfplan", ".rubocop_cache/"].each do |pattern|
      expect(dockerignore).to include(pattern), "missing #{pattern} in .dockerignore"
    end
    expect(gitignore).to include("gha-creds-*.json")
    expect(compose).to match(/google-cloud-cli:emulators@sha256:[0-9a-f]{64}/)
  end

  it "keeps the Docker cache warm twice-weekly without deploying" do
    expect(workflow).to include('cron: "0 6 * * 1,4"')
    expect(workflow).to include("workflow_dispatch:")
    expect(workflow).to include("if: github.event_name == 'schedule' || github.event_name == 'workflow_dispatch'")
    expect(workflow).to include("--output type=cacheonly")
    expect(workflow).to include("--cache-to type=gha,mode=max,ignore-error=true")
  end

  it "caches Terraform providers identically in the check and apply jobs" do
    expect(workflow.scan("TF_PLUGIN_CACHE_DIR: #{tf_plugin_cache_dir}").size).to eq(2)
    expect(workflow.scan("path: #{tf_plugin_cache_dir}").size).to eq(2)
    expect(workflow.scan("key: #{tf_cache_key}").size).to eq(2)
    expect(workflow.scan('mkdir -p "$TF_PLUGIN_CACHE_DIR"').size).to eq(2)
  end

  it "preserves the terraform_spec deploy contract strings" do
    expect(workflow).to include("needs: publish-image")
    expect(workflow).to include("if: github.ref == 'refs/heads/main' && github.event_name == 'push'\n")
    expect(workflow).to include("terraform init -backend=false")
    expect(workflow).to include(trivy_action)
  end

  it "normalises the generic x86_64-linux platform in Gemfile.lock" do
    expect(read_repo_file("Gemfile.lock")).to match(/^  x86_64-linux$/)
  end

  it "does not apt-get upgrade the runtime image at build time" do
    runtime_stage = read_repo_file("Dockerfile").split("AS runtime").last

    expect(runtime_stage).not_to include("apt-get upgrade")
    expect(runtime_stage).to include("tzdata")
  end
end
