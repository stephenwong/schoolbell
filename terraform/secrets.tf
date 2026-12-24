resource "google_secret_manager_secret" "this" {
  for_each = setunion(local.secret_names, local.coming_secrets)

  project   = var.project_id
  secret_id = each.value

  replication {
    auto {}
  }

  depends_on = [google_project_service.this]
}

resource "google_secret_manager_secret_iam_member" "runtime_accessor" {
  for_each = setunion(local.secret_names, local.coming_secrets)

  project   = var.project_id
  secret_id = google_secret_manager_secret.this[each.key].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.runtime.email}"

  depends_on = [google_project_service.this]
}
