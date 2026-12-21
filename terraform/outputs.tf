output "project_id" {
  value = var.project_id
}

output "region" {
  value = var.region
}

output "artifact_registry_repository" {
  value = google_artifact_registry_repository.app.repository_id
}

output "cloud_run_service" {
  value = google_cloud_run_v2_service.app.name
}

output "runtime_service_account" {
  value = google_service_account.runtime.email
}

output "deploy_service_account" {
  value = google_service_account.deploy.email
}

output "terraform_service_account" {
  value = google_service_account.terraform.email
}

output "workload_identity_provider" {
  value = google_iam_workload_identity_pool_provider.github.name
}

output "firestore_ttl_collections" {
  value = values(local.firestore_ttl_collections)
}
