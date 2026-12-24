resource "google_firestore_database" "default" {
  project     = var.project_id
  name        = "(default)"
  location_id = var.region
  type        = "FIRESTORE_NATIVE"

  depends_on = [google_project_service.this]
}

resource "google_firestore_field" "ttl" {
  for_each = local.firestore_ttl_collections

  project    = var.project_id
  database   = google_firestore_database.default.name
  collection = each.value
  field      = "expires_at"
  # Google may need longer than a deploy is allowed to take.
  skip_wait = true

  ttl_config {}

  depends_on = [google_project_service.this]
}
