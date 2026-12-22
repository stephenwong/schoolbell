terraform {
  required_version = ">= 1.9.0"

  backend "gcs" {
    # Terraform forbids variables in backend blocks, so this literal must
    # equal "<project_id>-schoolbell-tfstate" in prod.tfvars. Changing
    # project_id requires creating the new bucket and migrating state
    # (`terraform init -migrate-state`); see terraform/README.md.
    bucket = "schoolbell-sw01-schoolbell-tfstate"
    prefix = "schoolbell/prod"
  }

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 8.12"
    }
    google-beta = {
      source  = "hashicorp/google-beta"
      version = ">= 8.12"
    }
  }
}
