# One-time adoption of the existing SchoolBell production resources.
# These blocks are idempotent while the resources remain in remote state and
# can be removed after the first successful Terraform apply.

import {
  to = google_artifact_registry_repository.app
  id = "projects/${var.project_id}/locations/${var.region}/repositories/${var.artifact_registry_repo}"
}

import {
  to = google_firestore_database.default
  id = "projects/${var.project_id}/databases/(default)"
}

import {
  to = google_service_account.runtime
  id = "projects/${var.project_id}/serviceAccounts/${local.runtime_sa_name}@${var.project_id}.iam.gserviceaccount.com"
}

import {
  to = google_service_account.deploy
  id = "projects/${var.project_id}/serviceAccounts/${local.deploy_sa_name}@${var.project_id}.iam.gserviceaccount.com"
}

import {
  to = google_service_account.terraform
  id = "projects/${var.project_id}/serviceAccounts/${local.terraform_sa_name}@${var.project_id}.iam.gserviceaccount.com"
}

import {
  to = google_iam_workload_identity_pool.github
  id = "projects/${var.project_id}/locations/global/workloadIdentityPools/${local.wif_pool_id}"
}

import {
  to = google_iam_workload_identity_pool_provider.github
  id = "projects/${var.project_id}/locations/global/workloadIdentityPools/${local.wif_pool_id}/providers/${local.wif_provider_id}"
}

import {
  to = google_secret_manager_secret.this["ALLOWED_EMAILS"]
  id = "projects/${var.project_id}/secrets/ALLOWED_EMAILS"
}

import {
  to = google_secret_manager_secret.this["ALLOWED_NEWSLETTER_HOSTS"]
  id = "projects/${var.project_id}/secrets/ALLOWED_NEWSLETTER_HOSTS"
}

import {
  to = google_secret_manager_secret.this["DEFAULT_CALENDAR_ID"]
  id = "projects/${var.project_id}/secrets/DEFAULT_CALENDAR_ID"
}

import {
  to = google_secret_manager_secret.this["GEMINI_API_KEY"]
  id = "projects/${var.project_id}/secrets/GEMINI_API_KEY"
}

import {
  to = google_secret_manager_secret.this["GOOGLE_CLIENT_ID"]
  id = "projects/${var.project_id}/secrets/GOOGLE_CLIENT_ID"
}

import {
  to = google_secret_manager_secret.this["GOOGLE_CLIENT_SECRET"]
  id = "projects/${var.project_id}/secrets/GOOGLE_CLIENT_SECRET"
}

import {
  to = google_secret_manager_secret.this["SESSION_SECRET"]
  id = "projects/${var.project_id}/secrets/SESSION_SECRET"
}

import {
  to = google_secret_manager_secret.this["TOKEN_ENCRYPTION_KEY"]
  id = "projects/${var.project_id}/secrets/TOKEN_ENCRYPTION_KEY"
}

import {
  to = google_cloud_run_v2_service.app
  id = "projects/${var.project_id}/locations/${var.region}/services/${var.service_name}"
}

import {
  to = google_firebase_project.default
  id = "projects/${var.project_id}"
}

import {
  to = google_firebase_hosting_site.default
  id = "projects/${var.project_id}/sites/${var.project_id}"
}

import {
  to = google_firebaserules_ruleset.firestore
  id = "projects/schoolbell-sw01/rulesets/a190c931-75b9-4109-a620-6be954bbfd8f"
}

import {
  to = google_firebaserules_release.firestore
  id = "projects/${var.project_id}/releases/cloud.firestore"
}

import {
  to = google_firestore_field.ttl["notices"]
  id = "projects/${var.project_id}/databases/(default)/collectionGroups/${var.firestore_prefix}notices/fields/expires_at"
}

import {
  to = google_firestore_field.ttl["newsletters"]
  id = "projects/${var.project_id}/databases/(default)/collectionGroups/${var.firestore_prefix}newsletters/fields/expires_at"
}

import {
  to = google_firestore_field.ttl["usage_counters"]
  id = "projects/${var.project_id}/databases/(default)/collectionGroups/${var.firestore_prefix}usage_counters/fields/expires_at"
}
