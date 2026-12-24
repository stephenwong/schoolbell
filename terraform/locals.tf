locals {
  runtime_sa_name   = "schoolbell-run"
  deploy_sa_name    = "schoolbell-deploy"
  terraform_sa_name = "schoolbell-terraform"
  wif_pool_id       = "github-pool"
  wif_provider_id   = "github-provider"

  secret_names = toset([
    "ALLOWED_EMAILS",
    "ALLOWED_NEWSLETTER_HOSTS",
    "DEFAULT_CALENDAR_ID",
    "GEMINI_API_KEY",
    "GOOGLE_CLIENT_ID",
    "GOOGLE_CLIENT_SECRET",
    "SESSION_SECRET",
    "TOKEN_ENCRYPTION_KEY",
  ])

  # Created, but not given to the app yet: it can't start while a secret it reads
  # is empty. Once the secret has a value, move its name to secret_names above.
  coming_secrets = toset(["OPENROUTER_API_KEY"])

  # Deliberate exclusion: oauth_tokens is NOT a TTL collection. Its
  # `expires_at` field carries the ~1-hour OAuth access-token expiry
  # (written by the token store), not a document lifecycle deadline.
  # Adding oauth_tokens here would make Firestore TTL delete refresh-token
  # documents about an hour after each refresh. Do not add it.
  firestore_ttl_collections = {
    notices             = "${var.firestore_prefix}notices"
    routines            = "${var.firestore_prefix}routines"
    newsletters         = "${var.firestore_prefix}newsletters"
    usage_counters      = "${var.firestore_prefix}usage_counters"
    session_revocations = "${var.firestore_prefix}session_revocations"
    rate_limits         = "${var.firestore_prefix}rate_limits"
  }

  trusted_proxy_cidrs_from_file = [
    for line in split("\n", file("${path.module}/../config/trusted_proxy_cidrs.txt")) :
    trimspace(line)
    if length(trimspace(line)) > 0 && length(regexall("^#", trimspace(line))) == 0
  ]
  trusted_proxy_cidrs = var.trusted_proxy_cidrs != null ? var.trusted_proxy_cidrs : join(",", local.trusted_proxy_cidrs_from_file)

  terraform_project_roles = toset([
    "roles/artifactregistry.admin",
    "roles/browser",
    "roles/datastore.owner",
    "roles/firebase.admin",
    "roles/firebaserules.admin",
    "roles/iam.serviceAccountAdmin",
    "roles/iam.workloadIdentityPoolAdmin",
    "roles/resourcemanager.projectIamAdmin",
    "roles/run.admin",
    "roles/secretmanager.admin",
    "roles/serviceusage.serviceUsageAdmin",
  ])
}
