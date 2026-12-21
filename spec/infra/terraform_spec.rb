# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Terraform-managed Google Cloud infrastructure" do
  def read_repo_file(path)
    File.read(File.expand_path("../../#{path}", __dir__))
  end

  def terraform_source
    Dir.glob(File.expand_path("../../terraform/*.tf", __dir__)).map { |path| File.read(path) }.join("\n")
  end

  it "keeps the production cloud configuration in the Terraform root module" do
    %w[
      versions.tf variables.tf prod.tfvars locals.tf apis.tf artifact_registry.tf firestore.tf
      service_accounts.tf iam.tf wif.tf secrets.tf cloud_run.tf firebase.tf outputs.tf imports.tf README.md
    ].each do |file|
      expect(File).to exist(File.expand_path("../../terraform/#{file}", __dir__)), "missing terraform/#{file}"
    end
  end

  it "preserves the production Cloud Run runtime contract and manages the image via image_tag" do
    cloud_run = read_repo_file("terraform/cloud_run.tf")

    %w[
      RACK_ENV FIRESTORE_PROJECT_ID FIRESTORE_PREFIX GEMINI_MODEL CALENDAR_TIMEZONE MAX_DAILY_GEMINI_CALLS
      OAUTH_REDIRECT_URI TRUSTED_PROXY_HOPS TRUSTED_PROXY_CIDRS SCANNER_BAN_ENABLED
    ].each do |env_key|
      expect(cloud_run).to include(env_key)
    end

    expect(cloud_run).to include("local.secret_names")
    expect(cloud_run).to match(/memory\s+=\s+"512Mi"/)
    expect(cloud_run).to match(/min_instance_count\s+=\s+0/)
    expect(cloud_run).to match(/max_instance_count\s+=\s+2/)
    expect(cloud_run).to match(/max_instance_request_concurrency\s+=\s+10/)
    expect(cloud_run).to match(/timeout\s+=\s+"90s"/)
    expect(cloud_run).to match(/cpu_idle\s+=\s+true/)
    expect(cloud_run).to include("google_service_account.runtime.email")
    expect(cloud_run).to include("var.image_tag")
    expect(cloud_run).to match(%r{role\s+=\s+"roles/run\.invoker"})
    expect(cloud_run).to match(/member\s+=\s+"allUsers"/)
    expect(cloud_run).not_to include("ignore_changes")
  end

  it "preserves deploy SA/WIF invariants and keeps secret values out of Terraform" do
    iam = read_repo_file("terraform/iam.tf")
    wif = read_repo_file("terraform/wif.tf")
    locals = read_repo_file("terraform/locals.tf")
    secrets = read_repo_file("terraform/secrets.tf")

    expect(iam).to include("roles/run.admin")
    expect(terraform_source).not_to include("roles/run.developer")
    expect(wif).to include("https://token.actions.githubusercontent.com")
    expect(wif).to include("assertion.repository")
    expect(wif).to include("refs/heads/main")

    %w[
      GEMINI_API_KEY ALLOWED_EMAILS TOKEN_ENCRYPTION_KEY SESSION_SECRET GOOGLE_CLIENT_ID
      GOOGLE_CLIENT_SECRET DEFAULT_CALENDAR_ID ALLOWED_NEWSLETTER_HOSTS
    ].each do |secret|
      expect(locals).to include(secret)
    end

    expect(secrets).to include("google_secret_manager_secret")
    expect(terraform_source).not_to include("google_secret_manager_secret_version")
  end

  it "manages Firestore TTL policies and Firebase Hosting/rules releases" do
    firestore = read_repo_file("terraform/firestore.tf")
    firebase = read_repo_file("terraform/firebase.tf")
    locals = read_repo_file("terraform/locals.tf")

    %w[notices routines newsletters usage_counters session_revocations].each do |collection|
      expect(locals).to include(collection)
    end
    expect(firestore).to match(/field\s+=\s+"expires_at"/)
    expect(firestore).to include("ttl_config")
    expect(firestore).to include("google_firestore_database")

    expect(firebase).to include("google_firebase_hosting_version")
    expect(firebase).to include("google_firebase_hosting_release")
    expect(firebase).to match(/glob\s+=\s+"\*\*"/)
    expect(firebase).to match(/service_id\s+=\s+google_cloud_run_v2_service\.app\.name/)
    expect(firebase).to match(/region\s+=\s+var\.region/)
    expect(firebase).to include("google_firebaserules_ruleset")
    expect(firebase).to include("google_firebaserules_release")
    expect(firebase).to include("cloud.firestore")
    expect(firebase).to include("firestore.rules")
  end

  it "applies Terraform from GitHub Actions on main after publishing the image" do
    workflow = read_repo_file(".github/workflows/ci-cd.yml")

    expect(workflow).to include("terraform fmt -check -recursive")
    expect(workflow).to include("terraform init -backend=false")
    expect(workflow).to include("terraform validate")
    expect(workflow).to include("GCP_TERRAFORM_SA")
    expect(workflow).to include("GCP_DEPLOY_SA")
    expect(workflow).to include("GCP_WIF_PROVIDER")
    expect(workflow).to include("terraform plan")
    expect(workflow).to include("terraform apply")
    expect(workflow).to include("image_tag=${GITHUB_SHA}")
    expect(workflow).to include("publish-image")
    expect(workflow).to include("needs: publish-image")
    expect(workflow).not_to include("gcloud run deploy")
    expect(workflow).not_to include("--set-env-vars")
    expect(workflow).not_to include("--set-secrets")
    expect(workflow).not_to include("--allow-unauthenticated")
    expect(workflow).not_to include("PROD_OAUTH_REDIRECT_URI")
  end

  it "removes legacy cloud scripts and documents the Terraform workflow" do
    expect(File).not_to exist(File.expand_path("../../scripts/bootstrap.sh", __dir__))
    expect(File).not_to exist(File.expand_path("../../spec/scripts/bootstrap_spec.rb", __dir__))
    expect(File).not_to exist(File.expand_path("../../config/secrets.txt", __dir__))
    expect(File).not_to exist(File.expand_path("../../firebase.json", __dir__))

    expect(read_repo_file("AGENTS.md")).to include("Terraform")
    expect(read_repo_file("README.md")).to include("terraform/")
    expect(read_repo_file("docs/adr/README.md")).to include("013-terraform-managed-gcp-infrastructure.md")
  end
end
