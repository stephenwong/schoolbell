resource "google_project_iam_member" "runtime_datastore_user" {
  project = var.project_id
  role    = "roles/datastore.user"
  member  = "serviceAccount:${google_service_account.runtime.email}"

  depends_on = [google_project_service.this]
}

# NOTE: schoolbell-deploy intentionally has no roles/run.admin and no
# serviceAccountUser on the runtime account. Its only job is pushing the
# container image (roles/artifactregistry.writer in artifact_registry.tf);
# deploys run as schoolbell-terraform via Terraform apply. See ADR-019.
resource "google_project_iam_member" "terraform" {
  for_each = local.terraform_project_roles

  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.terraform.email}"

  depends_on = [google_project_service.this]
}

resource "google_service_account_iam_member" "terraform_act_as_runtime" {
  service_account_id = google_service_account.runtime.name
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${google_service_account.terraform.email}"

  depends_on = [google_project_service.this]
}
