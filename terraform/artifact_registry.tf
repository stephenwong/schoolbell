resource "google_artifact_registry_repository" "app" {
  project       = var.project_id
  location      = var.region
  repository_id = var.artifact_registry_repo
  description   = "SchoolBell container images"
  format        = "DOCKER"

  cleanup_policies {
    id     = "delete-old-tagged"
    action = "DELETE"

    condition {
      # 30 days (not 7): during a long apply failure the live SHA's
      # registry copy must survive so it can be redeployed by tag.
      older_than = "2592000s"
      tag_state  = "TAGGED"
    }
  }

  cleanup_policies {
    id     = "delete-untagged"
    action = "DELETE"

    condition {
      older_than = "86400s"
      tag_state  = "UNTAGGED"
    }
  }

  cleanup_policies {
    id     = "keep-recent-10"
    action = "KEEP"

    most_recent_versions {
      keep_count = 10
    }
  }

  depends_on = [google_project_service.this]
}

resource "google_artifact_registry_repository_iam_member" "deploy_writer" {
  project    = var.project_id
  location   = var.region
  repository = google_artifact_registry_repository.app.repository_id
  role       = "roles/artifactregistry.writer"
  member     = "serviceAccount:${google_service_account.deploy.email}"

  depends_on = [google_project_service.this]
}
