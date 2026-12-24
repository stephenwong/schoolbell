locals {
  project_services = toset([
    "run.googleapis.com",
    "artifactregistry.googleapis.com",
    "firestore.googleapis.com",
    "secretmanager.googleapis.com",
    "calendar-json.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "sts.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    "firebase.googleapis.com",
    "firebasehosting.googleapis.com",
    "firebaserules.googleapis.com",
    # Required by the Gemini extraction/Decisions calls when the API key is
    # bound to this project; harmless when the key lives in another project.
    "generativelanguage.googleapis.com",
  ])
}

resource "google_project_service" "this" {
  for_each = local.project_services

  project                    = var.project_id
  service                    = each.value
  disable_dependent_services = false
  disable_on_destroy         = false
}
