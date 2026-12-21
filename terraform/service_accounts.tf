resource "google_service_account" "runtime" {
  project      = var.project_id
  account_id   = local.runtime_sa_name
  display_name = "SchoolBell Cloud Run Runtime"

  depends_on = [google_project_service.this]
}

resource "google_service_account" "deploy" {
  project      = var.project_id
  account_id   = local.deploy_sa_name
  display_name = "SchoolBell GitHub Actions Deployer"

  depends_on = [google_project_service.this]
}

resource "google_service_account" "terraform" {
  project      = var.project_id
  account_id   = local.terraform_sa_name
  display_name = "SchoolBell GitHub Actions Terraform"

  depends_on = [google_project_service.this]
}
