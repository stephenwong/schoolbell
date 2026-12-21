terraform {
  required_version = ">= 1.9.0"

  backend "gcs" {
    bucket = "schoolbell-sw01-schoolbell-tfstate"
    prefix = "schoolbell/prod"
  }

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
    google-beta = {
      source  = "hashicorp/google-beta"
      version = "~> 8.12"
    }
  }
}
