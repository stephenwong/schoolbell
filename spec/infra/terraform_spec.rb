# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/config"

RSpec.describe "Terraform-managed Google Cloud infrastructure" do
  def read_repo_file(path)
    File.read(File.expand_path("../../#{path}", __dir__))
  end

  def prod_tfvars
    read_repo_file("terraform/prod.tfvars").each_line.filter_map do |line|
      match = line.match(/\A\s*([a-z_]+)\s*=\s*(.+?)\s*\z/)
      [match[1], match[2].delete('"')] if match
    end.to_h
  end

  def tfvar_string(name)
    prod_tfvars.fetch(name)
  end

  def terraform_config
    Dir.glob(File.expand_path("../../terraform/*.{tf,tfvars}", __dir__)).map { |path| File.read(path) }.join("\n")
  end

  it "keeps the production cloud configuration in the Terraform root module" do
    %w[
      versions.tf providers.tf variables.tf prod.tfvars locals.tf apis.tf artifact_registry.tf firestore.tf
      service_accounts.tf iam.tf wif.tf secrets.tf cloud_run.tf firebase.tf outputs.tf README.md
    ].each do |file|
      expect(File).to exist(File.expand_path("../../terraform/#{file}", __dir__)), "missing terraform/#{file}"
    end
    expect(File).not_to exist(File.expand_path("../../terraform/imports.tf", __dir__))
  end

  it "preserves the production Cloud Run runtime contract and manages the image via image_tag" do
    cloud_run = read_repo_file("terraform/cloud_run.tf")

    %w[
      RACK_ENV FIRESTORE_PROJECT_ID FIRESTORE_PREFIX GEMINI_MODEL GEMINI_DECISION_MODEL ALLOWED_HOSTS
      CALENDAR_TIMEZONE MAX_DAILY_GEMINI_CALLS OAUTH_REDIRECT_URI TRUSTED_PROXY_HOPS TRUSTED_PROXY_CIDRS
      SCANNER_BAN_ENABLED
    ].each do |env_key|
      expect(cloud_run).to include(env_key)
    end

    expect(cloud_run).to match(/RACK_ENV\s+=\s+"production"/)
    expect(cloud_run).to match(/GEMINI_DECISION_MODEL\s+=\s+var\.gemini_decision_model/)
    expect(cloud_run).to match(/ALLOWED_HOSTS\s+=\s+"\$\{var\.project_id\}\.web\.app"/)
    expect(cloud_run).to include("local.secret_names")
    expect(cloud_run).to include("google_secret_manager_secret_iam_member.runtime_accessor")
    expect(cloud_run).to match(/memory\s+=\s+"512Mi"/)
    expect(cloud_run.scan(/max_instance_count\s+=\s+2/).size).to eq(2)
    expect(cloud_run).to match(/max_instance_request_concurrency\s+=\s+10/)
    expect(cloud_run).to match(/timeout\s+=\s+"90s"/)
    expect(cloud_run).to match(/cpu_idle\s+=\s+true/)
    expect(cloud_run).to include("google_service_account.runtime.email")
    expect(cloud_run).to include("var.image_tag")
    expect(cloud_run).to match(%r{role\s+=\s+"roles/run\.invoker"})
    expect(cloud_run).to match(/member\s+=\s+"allUsers"/)
  end

  it "preserves deploy SA/WIF invariants and keeps secret values out of Terraform" do
    iam = read_repo_file("terraform/iam.tf")
    wif = read_repo_file("terraform/wif.tf")
    locals = read_repo_file("terraform/locals.tf")
    secrets = read_repo_file("terraform/secrets.tf")

    # The deploy SA is only an image pusher: no run.admin, no act-as-runtime.
    # Deploys run as the Terraform SA, which keeps run.admin via locals.
    expect(iam).not_to include("deploy_run_admin")
    expect(iam).not_to include("deploy_act_as_runtime")
    expect(iam).not_to include("google_service_account.deploy.email")
    expect(iam).to include("terraform_act_as_runtime")
    expect(locals).to include('"roles/run.admin"')
    expect(terraform_config).not_to include("roles/run.developer")
    expect(wif).to include("https://token.actions.githubusercontent.com")
    expect(wif).to match(
      %r{attribute_condition\s*=\s*".*assertion\.repository == '.*'\s*&&\s*assertion\.ref == 'refs/heads/main'".*}
    )

    %w[
      GEMINI_API_KEY ALLOWED_EMAILS TOKEN_ENCRYPTION_KEY SESSION_SECRET GOOGLE_CLIENT_ID
      GOOGLE_CLIENT_SECRET DEFAULT_CALENDAR_ID ALLOWED_NEWSLETTER_HOSTS
    ].each do |secret|
      expect(locals).to include(secret)
    end

    expect(secrets).to include("google_secret_manager_secret")
    expect(terraform_config).not_to include("google_secret_manager_secret_version")
  end

  it "manages Firestore TTL policies and Firebase Hosting/rules releases" do
    firestore = read_repo_file("terraform/firestore.tf")
    firebase = read_repo_file("terraform/firebase.tf")
    locals = read_repo_file("terraform/locals.tf")
    prod_tfvars = read_repo_file("terraform/prod.tfvars")

    expect(prod_tfvars).to match(/firestore_prefix\s+=\s+"prod_"/)
    expect(terraform_config).not_to match(/staging/i)

    %w[notices routines newsletters usage_counters session_revocations rate_limits].each do |collection|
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
    expect(workflow).to match(/service_account:\s+\$\{\{\s*vars\.GCP_TERRAFORM_SA\s*\}\}/)
    expect(workflow).to match(/service_account:\s+\$\{\{\s*vars\.GCP_DEPLOY_SA\s*\}\}/)
    expect(workflow).to include("GCP_WIF_PROVIDER")
    expect(workflow).to include("environment: production")
    expect(workflow).to include("if: github.ref == 'refs/heads/main' && github.event_name == 'push'")
    expect(workflow).to match(%r{sed -nE .*project_id.*terraform/prod\.tfvars})
    expect(workflow).to match(%r{sed -nE .*region.*terraform/prod\.tfvars})
    expect(workflow).to match(%r{sed -nE .*artifact_registry_repo.*terraform/prod\.tfvars})
    expect(workflow).to match(
      /terraform plan .*-var-file=prod\.tfvars .*-var="image_tag=\$\{GITHUB_SHA\}" .*-out=tfplan/
    )
    expect(workflow).to match(/terraform apply .*-auto-approve tfplan/)
    expect(workflow).to include("publish-image")
    expect(workflow).to include("needs: publish-image")
    expect(workflow).to include("aquasecurity/trivy-action@ed142fd0673e97e23eac54620cfb913e5ce36c25 # v0.36.0")
    expect(workflow).not_to include("aquasecurity/trivy-action@master")
    expect(workflow).not_to include("vars.GCP_PROJECT_ID")
    expect(workflow).not_to include("vars.GCP_REGION")
    expect(workflow).not_to include("vars.AR_REPO")
    expect(workflow).not_to include("gcloud run deploy")
    expect(workflow).not_to include("--set-env-vars")
    expect(workflow).not_to include("--set-secrets")
    expect(workflow).not_to include("--allow-unauthenticated")
    expect(workflow).not_to include("PROD_OAUTH_REDIRECT_URI")
    expect(workflow).not_to include("GCP_RUNTIME_SA")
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

  it "mirrors Config bounds in Terraform validation blocks so bad values fail at plan" do
    variables = read_repo_file("terraform/variables.tf")

    expect(variables.scan("validation {").size).to be >= 10
    expect(variables).to include("var.max_daily_gemini_calls <= 50")
    expect(variables).to include("var.max_daily_gemini_calls > 0")
    expect(variables).to include("var.trusted_proxy_hops >= 1 && var.trusted_proxy_hops <= 5")
    expect(variables).to include('can(regex("^https://')
    expect(variables).to include("var.oauth_redirect_uri))")
    expect(variables.scan('can(regex("^[a-zA-Z0-9._-]+$", var.').size).to eq(2)
    expect(variables).to include('can(regex("^[a-zA-Z0-9_-]*$", var.firestore_prefix))')
    expect(variables).to include("can(cidrhost(trimspace(cidr), 0))")
    expect(variables).to include("var.trusted_proxy_cidrs == null ? true :")
    expect(variables)
      .to include("anytrue([for cidr in split(\",\", var.trusted_proxy_cidrs) : length(trimspace(cidr)) > 0])")
  end

  it "builds a real production Config from prod.tfvars (dummy secret values only)" do
    cloud_run = read_repo_file("terraform/cloud_run.tf")
    variables_tf = read_repo_file("terraform/variables.tf")
    decision_default = variables_tf[/variable "gemini_decision_model" \{[^}]*default\s+=\s+"([^"]+)"/m, 1]
    cidr_lines = read_repo_file("config/trusted_proxy_cidrs.txt").each_line.map(&:strip)
    cidrs_from_file = cidr_lines.reject { |line| line.empty? || line.start_with?("#") }.join(",")
    derived_allowed_hosts = if cloud_run.match?(/ALLOWED_HOSTS\s+=\s+"\$\{var\.project_id\}\.web\.app"/)
                              "#{tfvar_string("project_id")}.web.app"
                            end

    env = TEST_ENV.merge(
      "RACK_ENV" => "production",
      "FIRESTORE_PROJECT_ID" => tfvar_string("project_id"),
      "FIRESTORE_PREFIX" => tfvar_string("firestore_prefix"),
      "GEMINI_MODEL" => tfvar_string("gemini_model"),
      "GEMINI_DECISION_MODEL" => prod_tfvars.fetch("gemini_decision_model", decision_default),
      "CALENDAR_TIMEZONE" => tfvar_string("calendar_timezone"),
      "MAX_DAILY_GEMINI_CALLS" => tfvar_string("max_daily_gemini_calls"),
      "OAUTH_REDIRECT_URI" => tfvar_string("oauth_redirect_uri"),
      "TRUSTED_PROXY_HOPS" => tfvar_string("trusted_proxy_hops"),
      "TRUSTED_PROXY_CIDRS" => prod_tfvars.fetch("trusted_proxy_cidrs", cidrs_from_file),
      "SCANNER_BAN_ENABLED" => tfvar_string("scanner_ban_enabled"),
      "ALLOWED_HOSTS" => derived_allowed_hosts,
      "ALLOWED_NEWSLETTER_HOSTS" => "school.example.edu.au"
    )
    config = SchoolBell::Config.new(env)

    expect(config.production?).to be(true)
    expect(config.max_daily_gemini_calls).to eq(tfvar_string("max_daily_gemini_calls").to_i)
    expect(config.trusted_proxy_hops).to eq(tfvar_string("trusted_proxy_hops").to_i)
    expect(config.calendar_timezone).to eq(tfvar_string("calendar_timezone"))
    expect(config.gemini_decision_model).to eq(decision_default)
    expect(config.allowed_hosts).to eq(["#{tfvar_string("project_id")}.web.app"])
    # The harness must catch the mutated bounds Terraform validate ignores.
    expect { SchoolBell::Config.new(env.merge("MAX_DAILY_GEMINI_CALLS" => "51")) }
      .to raise_error(SchoolBell::ConfigError, /cannot exceed 50/)
    expect { SchoolBell::Config.new(env.merge("TRUSTED_PROXY_HOPS" => "6")) }
      .to raise_error(SchoolBell::ConfigError, /between 1 and 5/)
    expect do
      SchoolBell::Config.new(env.merge("OAUTH_REDIRECT_URI" => tfvar_string("oauth_redirect_uri").sub("https://",
                                                                                                      "http://")))
    end
      .to raise_error(SchoolBell::ConfigError, %r{https://})
  end

  it "keeps ALLOWED_HOSTS and the OAuth host coupled to project_id" do
    oauth_host = tfvar_string("oauth_redirect_uri").sub(%r{\Ahttps://}, "").split("/").first

    expect(oauth_host).to eq("#{tfvar_string("project_id")}.web.app")
    expect(read_repo_file("terraform/cloud_run.tf"))
      .to match(/ALLOWED_HOSTS\s+=\s+"\$\{var\.project_id\}\.web\.app"/)
  end

  it "keeps the state backend bucket literal equal to <project_id>-schoolbell-tfstate" do
    versions = read_repo_file("terraform/versions.tf")
    bucket = versions[/bucket\s+=\s+"([^"]+)"/, 1]

    expect(bucket).to eq("#{tfvar_string("project_id")}-schoolbell-tfstate")
    expect(versions).to include("-migrate-state")
  end

  it "excludes oauth_tokens from the exact TTL collection set" do
    locals = read_repo_file("terraform/locals.tf")
    ttl_map = locals[/firestore_ttl_collections = \{(.*?)\n  \}/m, 1].to_s
    keys = ttl_map.scan(/^\s+(\w+)\s+=/).flatten

    expect(keys).to eq(%w[notices routines newsletters usage_counters session_revocations rate_limits])
    expect(keys).not_to include("oauth_tokens")
    expect(locals).to include("oauth_tokens is NOT a TTL collection")
  end

  it "retains tagged images for 30 days and keeps the 10 most recent" do
    registry = read_repo_file("terraform/artifact_registry.tf")

    expect(registry).to include('older_than = "2592000s"')
    expect(registry).to include('"keep-recent-10"')
    expect(registry).to match(/keep_count\s+=\s+10/)
    expect(registry).not_to include("604800s")
    expect(registry).not_to include("keep-recent-3")
  end

  it "enables the Generative Language API in Terraform" do
    expect(read_repo_file("terraform/apis.tf")).to include('"generativelanguage.googleapis.com"')
  end

  it "defaults the decision model through a Terraform variable like GEMINI_MODEL" do
    expect(read_repo_file("terraform/variables.tf"))
      .to match(/variable "gemini_decision_model" \{[^}]*default\s+=\s+"gemini-decision-2"/m)
    expect(read_repo_file("terraform/cloud_run.tf"))
      .to match(/GEMINI_DECISION_MODEL\s+=\s+var\.gemini_decision_model/)
  end
end
