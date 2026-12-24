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

  def secret_names
    read_repo_file("terraform/locals.tf")[/secret_names = toset\(\[(.*?)\]\)/m, 1].scan(/"(\w+)"/).flatten
  end

  def default_proxy_cidrs
    lines = read_repo_file("config/trusted_proxy_cidrs.txt").each_line.map(&:strip)
    lines.reject { |line| line.empty? || line.start_with?("#") }.join(",")
  end

  # What one right-hand side in cloud_run.tf works out to with prod.tfvars.
  def terraform_value(expression)
    ternary = /\Avar\.(\w+) \? "true" : "false"\z/
    case expression
    when "local.trusted_proxy_cidrs" then prod_tfvars.fetch("trusted_proxy_cidrs", default_proxy_cidrs)
    when /\A(?:tostring\()?var\.(\w+)\)?\z/, ternary then tfvar_string(Regexp.last_match(1))
    when /\A"(.*)"\z/ then Regexp.last_match(1).gsub(/\$\{var\.(\w+)\}/) { tfvar_string(Regexp.last_match(1)) }
    else raise "cloud_run.tf: can't read #{expression}"
    end
  end

  def plain_env
    block = read_repo_file("terraform/cloud_run.tf")[/plain_env = \{\n(.*?)\n  \}/m, 1]
    block.scan(/^\s+([A-Z_]+)\s+= (.+)$/).to_h { |name, expression| [name, terraform_value(expression)] }
  end

  # Only what Terraform passes to the app, so a setting it forgets is missing here too.
  let(:production_env) do
    secrets = secret_names.to_h { |name| [name, TEST_ENV.fetch(name, "school.example.edu.au")] }
    secrets.merge(plain_env)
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
      ALLOWED_EMAILS ALLOWED_NEWSLETTER_HOSTS DEFAULT_CALENDAR_ID GOOGLE_CLIENT_ID
      GOOGLE_CLIENT_SECRET OPENROUTER_API_KEY SESSION_SECRET TOKEN_ENCRYPTION_KEY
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

  it "lists every secret that needs a first value in the one-time setup" do
    setup = read_repo_file("terraform/README.md")[/^## One-time setup.*?(?=^## )/m].to_s
    names = read_repo_file("terraform/locals.tf")[/secret_names = toset\(\[(.*?)\]\)/m, 1].scan(/"(\w+)"/).flatten

    expect(names).not_to be_empty
    expect(names.reject { |name| setup.include?("`#{name}`") }).to eq([])
  end

  it "denies all direct access to Firestore, and publishes that with the hosting rewrite" do
    rules = read_repo_file("firestore.rules")
    firebase = read_repo_file("terraform/firebase.tf")

    expect(rules).to include("match /{document=**}")
    expect(rules.scan(/\ballow\b[^;]*/)).to eq(["allow read, write: if false"])
    expect(firebase).to include('content = file("${path.module}/../firestore.rules")')
    expect(firebase).to match(/"google_firebaserules_release".*?name\s+= "cloud\.firestore"\n\s+ruleset_name/m)
    expect(firebase).to include("google_firebase_hosting_release")
    expect(firebase).to match(/glob\s+=\s+"\*\*"/)
    expect(firebase).to match(/service_id\s+=\s+google_cloud_run_v2_service\.app\.name/)
    expect(firebase).to match(/region\s+=\s+var\.region/)
    expect(read_repo_file("terraform/firestore.tf")).to match(/field\s+=\s+"expires_at".*?ttl_config/m)
    expect(terraform_config).not_to match(/staging/i)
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
    expect(variables).to include("var.max_daily_ai_calls <= 50")
    expect(variables).to include("var.max_daily_ai_calls > 0")
    expect(variables).to include("var.trusted_proxy_hops >= 1 && var.trusted_proxy_hops <= 5")
    expect(variables).to include('can(regex("^https://')
    expect(variables).to include("var.oauth_redirect_uri))")
    expect(variables.scan('can(regex("^[a-zA-Z0-9._-]+/[a-zA-Z0-9._:-]+$", var.').size).to eq(2)
    expect(variables).to include('can(regex("^[a-zA-Z0-9_-]*$", var.firestore_prefix))')
    expect(variables).to include("can(cidrhost(trimspace(cidr), 0))")
    expect(variables).to include("var.trusted_proxy_cidrs == null ? true :")
    expect(variables)
      .to include("anytrue([for cidr in split(\",\", var.trusted_proxy_cidrs) : length(trimspace(cidr)) > 0])")
  end

  it "builds a real production Config from the settings Terraform passes (dummy secret values only)" do
    expect(plain_env.keys).to contain_exactly(
      *%w[RACK_ENV FIRESTORE_PROJECT_ID FIRESTORE_PREFIX EXTRACTION_MODEL DECISION_MODEL ALLOWED_HOSTS
          CALENDAR_TIMEZONE MAX_DAILY_AI_CALLS OAUTH_REDIRECT_URI TRUSTED_PROXY_HOPS TRUSTED_PROXY_CIDRS
          SCANNER_BAN_ENABLED]
    )
    config = SchoolBell::Config.new(production_env)

    expect(config.production?).to be(true)
    expect(config.firestore_prefix).to eq("prod_")
    expect(config.trusted_proxy_hops).to eq(2)
    expect(config.scanner_ban_enabled).to be(true)
    expect(config.max_daily_ai_calls).to eq(tfvar_string("max_daily_ai_calls").to_i)
    expect(config.calendar_timezone).to eq(tfvar_string("calendar_timezone"))
    expect(config.extraction_model).to eq(tfvar_string("extraction_model"))
    expect(config.decision_model).to eq(tfvar_string("decision_model"))
    expect(config.allowed_hosts).to eq(["#{tfvar_string("project_id")}.web.app"])
    expect(URI(tfvar_string("oauth_redirect_uri")).host).to eq(config.allowed_hosts.first)
  end

  it "keeps the cost limits, the public route to the app and old images to roll back to" do
    cloud_run = read_repo_file("terraform/cloud_run.tf")
    registry = read_repo_file("terraform/artifact_registry.tf")

    expect(cloud_run.scan(/max_instance_count\s+=\s+(.+)$/).flatten).to eq(%w[2 2])
    expect(cloud_run.scan(/min_instance_count\s+=\s+(.+)$/).flatten).to eq(%w[0 0])
    [/memory\s+=\s+"512Mi"$/, /max_instance_request_concurrency\s+=\s+10$/, /timeout\s+=\s+"90s"$/,
     /cpu_idle\s+=\s+true$/, /service_account\s+=\s+google_service_account\.runtime\.email$/,
     /image\s+=\s+local\.image$/, /for_each = local\.plain_env$/, /for_each = local\.secret_names$/,
     /google_secret_manager_secret_iam_member\.runtime_accessor/, %r{role\s+=\s+"roles/run\.invoker"$},
     /member\s+=\s+"allUsers"$/].each { |setting| expect(cloud_run).to match(setting) }
    expect(cloud_run).to include("app:${var.image_tag}")
    expect(registry).to match(/older_than\s+=\s+"2592000s"/)
    expect(registry).to match(/keep_count\s+=\s+10$/)
  end

  # The harness must catch the mutated bounds Terraform validate ignores.
  it "rejects production MAX_DAILY_AI_CALLS above the Config bound" do
    expect { SchoolBell::Config.new(production_env.merge("MAX_DAILY_AI_CALLS" => "51")) }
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

  it "sets the decision model explicitly in prod.tfvars through a Terraform variable like EXTRACTION_MODEL" do
    variables_tf = read_repo_file("terraform/variables.tf")
    decision_block = variables_tf[/variable "decision_model" \{(.*?)\n\}/m, 1]

    expect(decision_block).not_to include("default")
    expect(tfvar_string("decision_model")).to eq("google/gemini-decision-2")
    expect(read_repo_file("terraform/cloud_run.tf"))
      .to match(/DECISION_MODEL\s+=\s+var\.decision_model/)
  end
end
