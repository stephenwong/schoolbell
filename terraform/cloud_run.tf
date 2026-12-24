locals {
  plain_env = {
    RACK_ENV              = "production"
    FIRESTORE_PROJECT_ID  = var.project_id
    FIRESTORE_PREFIX      = var.firestore_prefix
    GEMINI_MODEL          = var.gemini_model
    GEMINI_DECISION_MODEL = var.gemini_decision_model
    # Firebase Hosting site_id is var.project_id, so the public hostname
    # always moves together with the project (see terraform_spec.rb).
    ALLOWED_HOSTS          = "${var.project_id}.web.app"
    CALENDAR_TIMEZONE      = var.calendar_timezone
    MAX_DAILY_GEMINI_CALLS = tostring(var.max_daily_gemini_calls)
    OAUTH_REDIRECT_URI     = var.oauth_redirect_uri
    TRUSTED_PROXY_HOPS     = tostring(var.trusted_proxy_hops)
    TRUSTED_PROXY_CIDRS    = local.trusted_proxy_cidrs
    SCANNER_BAN_ENABLED    = var.scanner_ban_enabled ? "true" : "false"
  }

  image = "${var.region}-docker.pkg.dev/${var.project_id}/${var.artifact_registry_repo}/app:${var.image_tag}"
}

resource "google_cloud_run_v2_service" "app" {
  project  = var.project_id
  name     = var.service_name
  location = var.region
  ingress  = "INGRESS_TRAFFIC_ALL"

  depends_on = [
    google_project_service.this,
    google_secret_manager_secret_iam_member.runtime_accessor,
  ]

  scaling {
    min_instance_count = 0
    max_instance_count = 2
  }

  template {
    labels                           = { deploy_run = var.deploy_run }
    service_account                  = google_service_account.runtime.email
    max_instance_request_concurrency = 10
    timeout                          = "90s"

    scaling {
      min_instance_count = 0
      max_instance_count = 2
    }

    containers {
      image = local.image

      resources {
        limits = {
          cpu    = "1000m"
          memory = "512Mi"
        }
        cpu_idle          = true
        startup_cpu_boost = true
      }

      dynamic "env" {
        for_each = local.plain_env
        content {
          name  = env.key
          value = env.value
        }
      }

      dynamic "env" {
        for_each = local.secret_names
        content {
          name = env.value

          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.this[env.value].secret_id
              version = "latest"
            }
          }
        }
      }
    }
  }
}

resource "google_cloud_run_v2_service_iam_member" "public_invoker" {
  project  = var.project_id
  location = var.region
  name     = google_cloud_run_v2_service.app.name
  role     = "roles/run.invoker"
  member   = "allUsers"
}
