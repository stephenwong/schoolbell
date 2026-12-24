# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/config"
require_relative "../../lib/store/firestore_repo"
require_relative "../support/repo_file_helpers"

RSpec.describe "Terraform-managed Google Cloud infrastructure" do
  include RepoFileHelpers

  def prod_tfvars
    @prod_tfvars ||= read_repo_file("terraform/prod.tfvars").each_line.filter_map do |line|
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

  let(:production_env) do
    cloud_run = read_repo_file("terraform/cloud_run.tf")
    cidr_lines = read_repo_file("config/trusted_proxy_cidrs.txt").each_line.map(&:strip)
    cidrs_from_file = cidr_lines.reject { |line| line.empty? || line.start_with?("#") }.join(",")
    derived_allowed_hosts = if cloud_run.match?(/ALLOWED_HOSTS\s+=\s+"\$\{var\.project_id\}\.web\.app"/)
                              "#{tfvar_string("project_id")}.web.app"
                            end

    TEST_ENV.merge(
      "RACK_ENV" => "production",
      "FIRESTORE_PROJECT_ID" => tfvar_string("project_id"),
      "FIRESTORE_PREFIX" => tfvar_string("firestore_prefix"),
      "GEMINI_MODEL" => tfvar_string("gemini_model"),
      "GEMINI_DECISION_MODEL" => tfvar_string("gemini_decision_model"),
      "CALENDAR_TIMEZONE" => tfvar_string("calendar_timezone"),
      "MAX_DAILY_GEMINI_CALLS" => tfvar_string("max_daily_gemini_calls"),
      "OAUTH_REDIRECT_URI" => tfvar_string("oauth_redirect_uri"),
      "TRUSTED_PROXY_HOPS" => tfvar_string("trusted_proxy_hops"),
      "TRUSTED_PROXY_CIDRS" => prod_tfvars.fetch("trusted_proxy_cidrs", cidrs_from_file),
      "SCANNER_BAN_ENABLED" => tfvar_string("scanner_ban_enabled"),
      "ALLOWED_HOSTS" => derived_allowed_hosts,
      "ALLOWED_NEWSLETTER_HOSTS" => "school.example.edu.au"
    )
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

    secret_block = locals[/secret_names = toset\(\[(.*?)\]\)/m, 1].to_s
    secret_names = secret_block.scan(/"([^"]+)"/).flatten
    expected_secret_names = %w[
      ALLOWED_EMAILS ALLOWED_NEWSLETTER_HOSTS DEFAULT_CALENDAR_ID GEMINI_API_KEY GOOGLE_CLIENT_ID
      GOOGLE_CLIENT_SECRET SESSION_SECRET TOKEN_ENCRYPTION_KEY
    ]
    expect(secret_names.sort).to eq(expected_secret_names.sort)

    expect(secrets).to include("google_secret_manager_secret")
    expect(terraform_config).not_to include("google_secret_manager_secret_version")
  end

  # GitHub Actions can't create what it needs to sign in and upload, so the
  # owner's one local apply has to cover all of it.
  it "has the one-time setup create everything the first push needs" do
    setup = read_repo_file("terraform/README.md")[/^## One-time setup.*?(?=^## )/m].to_s
    targets = setup.scan(/-target=(\w+)\.(\w+)/)
    declared = terraform_config.scan(/^resource "(\w+)" "(\w+)"/)

    expect(targets).to contain_exactly(
      %w[google_project_service this],
      %w[google_artifact_registry_repository_iam_member deploy_writer],
      %w[google_iam_workload_identity_pool_provider github],
      %w[google_project_iam_member terraform],
      %w[google_secret_manager_secret_iam_member runtime_accessor],
      %w[google_service_account_iam_member deploy_workload_identity_user],
      %w[google_service_account_iam_member terraform_act_as_runtime],
      %w[google_service_account_iam_member terraform_workload_identity_user]
    )
    expect(declared).to include(*targets)
    # Terraform can't turn these two on itself: it needs them to start.
    expect(setup).to include("gcloud services enable serviceusage.googleapis.com cloudresourcemanager.googleapis.com")
    # The four services Google lists for signing in from a deployment pipeline.
    expect(read_repo_file("terraform/apis.tf"))
      .to include('"iam.googleapis.com"', '"cloudresourcemanager.googleapis.com"',
                  '"iamcredentials.googleapis.com"', '"sts.googleapis.com"')
    # Kept outside Terraform, which would otherwise manage its own state bucket.
    expect(setup).to match(/buckets add-iam-policy-binding.*schoolbell-terraform@.*storage\.admin/m)
  end

  it "creates a coming secret without giving it to the app, which can't start while it is empty" do
    expect(read_repo_file("terraform/locals.tf")).to match(/^  coming_secrets = toset\(\["OPENROUTER_API_KEY"\]\)/)
    all = "for_each = setunion(local.secret_names, local.coming_secrets)"
    expect(read_repo_file("terraform/secrets.tf").scan(all).size).to eq(2)
    expect(read_repo_file("terraform/cloud_run.tf")).not_to match(/coming_secrets|OPENROUTER/)
  end

  it "lists every secret that needs a first value in the one-time setup" do
    setup = read_repo_file("terraform/README.md")[/^## One-time setup.*?(?=^## )/m].to_s
    names = read_repo_file("terraform/locals.tf")[/secret_names = toset\(\[(.*?)\]\)/m, 1].scan(/"(\w+)"/).flatten

    expect(names).not_to be_empty
    expect(names.reject { |name| setup.include?("`#{name}`") }).to eq([])
  end

  it "manages Firestore TTL policies and Firebase Hosting/rules releases" do
    firestore = read_repo_file("terraform/firestore.tf")
    firebase = read_repo_file("terraform/firebase.tf")
    locals = read_repo_file("terraform/locals.tf")
    prod_tfvars_text = read_repo_file("terraform/prod.tfvars")

    expect(prod_tfvars_text).to match(/firestore_prefix\s+=\s+"prod_"/)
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

  it "removes legacy cloud scripts and documents the Terraform workflow" do
    expect(File).not_to exist(File.expand_path("../../scripts/bootstrap.sh", __dir__))
    expect(File).not_to exist(File.expand_path("../../spec/scripts/bootstrap_spec.rb", __dir__))
    expect(File).not_to exist(File.expand_path("../../config/secrets.txt", __dir__))
    expect(File).not_to exist(File.expand_path("../../firebase.json", __dir__))

    expect(read_repo_file("AGENTS.md")).to match(%r{live in `terraform/` \(single source of truth})
    expect(read_repo_file("README.md").scan(/\]\(([^)]+)\)/).flatten).to include("terraform/README.md")
    expect(read_repo_file("docs/adr/README.md").scan(/\((\d{3}-[^)]+\.md)\)/).flatten)
      .to include("013-terraform-managed-gcp-infrastructure.md")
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
    config = SchoolBell::Config.new(production_env)

    expect(config.production?).to be(true)
    expect(config.max_daily_gemini_calls).to eq(tfvar_string("max_daily_gemini_calls").to_i)
    expect(config.trusted_proxy_hops).to eq(tfvar_string("trusted_proxy_hops").to_i)
    expect(config.calendar_timezone).to eq(tfvar_string("calendar_timezone"))
    expect(config.gemini_decision_model).to eq(tfvar_string("gemini_decision_model"))
    expect(config.allowed_hosts).to eq(["#{tfvar_string("project_id")}.web.app"])
  end

  # The harness must catch the mutated bounds Terraform validate ignores.
  it "rejects production MAX_DAILY_GEMINI_CALLS above the Config bound" do
    expect { SchoolBell::Config.new(production_env.merge("MAX_DAILY_GEMINI_CALLS" => "51")) }
      .to raise_error(SchoolBell::ConfigError, /cannot exceed 50/)
  end

  it "rejects production TRUSTED_PROXY_HOPS above the Config bound" do
    expect { SchoolBell::Config.new(production_env.merge("TRUSTED_PROXY_HOPS" => "6")) }
      .to raise_error(SchoolBell::ConfigError, /between 1 and 5/)
  end

  it "rejects a non-https production OAUTH_REDIRECT_URI from prod.tfvars" do
    expect do
      SchoolBell::Config.new(production_env.merge("OAUTH_REDIRECT_URI" => tfvar_string("oauth_redirect_uri").sub("https://",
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
  end

  # Copied state still lists the old project's resources, so Terraform would try to
  # delete the old site.
  it "tells people to start a new project with empty state" do
    %w[terraform/versions.tf terraform/README.md].each do |path|
      text = read_repo_file(path)
      expect(text).to include("terraform init -reconfigure"), path
      expect(text).not_to match(/(?<!never )(?<!not )(?:run|running) `?terraform init -migrate-state/i), path
    end
  end

  it "waits for GitHub's identity pool before letting it sign in as an account" do
    expect(read_repo_file("terraform/wif.tf"))
      .to include("principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/")
  end

  # Google can take longer to build one than a deploy may last, and a deploy that is
  # cut off leaves the state locked.
  it "doesn't wait for Google to build an expiry rule" do
    expect(read_repo_file("terraform/firestore.tf")).to match(/"google_firestore_field" "ttl" \{.*?skip_wait\s+= true/m)
  end

  it "excludes oauth_tokens from the exact TTL collection set" do
    locals = read_repo_file("terraform/locals.tf")
    ttl_map = locals[/firestore_ttl_collections = \{(.*?)\n  \}/m, 1].to_s
    keys = ttl_map.scan(/^\s+(\w+)\s+=/).flatten
    ruby_collections = [
      SchoolBell::Store::NoticeStore,
      SchoolBell::Store::RoutineStore,
      SchoolBell::Store::NewsletterStore,
      SchoolBell::Store::UsageCounterStore,
      SchoolBell::Store::SessionRevocationStore,
      SchoolBell::Store::RateLimitStore
    ].map { |klass| klass::COLLECTION }

    # Exact set equality: adding oauth_tokens/settings to the TF map, or a new
    # Ruby expires_at collection missing from the map, fails here.
    expect(keys).to match_array(ruby_collections)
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

  it "sets the decision model explicitly in prod.tfvars through a Terraform variable like GEMINI_MODEL" do
    variables_tf = read_repo_file("terraform/variables.tf")
    decision_block = variables_tf[/variable "gemini_decision_model" \{(.*?)\n\}/m, 1]

    expect(decision_block).not_to include("default")
    expect(tfvar_string("gemini_decision_model")).to eq("gemini-decision-2")
    expect(read_repo_file("terraform/cloud_run.tf"))
      .to match(/GEMINI_DECISION_MODEL\s+=\s+var\.gemini_decision_model/)
  end
end
