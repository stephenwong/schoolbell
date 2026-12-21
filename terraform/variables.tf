variable "project_id" {
  type        = string
  description = "Google Cloud project ID."
}

variable "region" {
  type        = string
  description = "Primary Google Cloud region."
}

variable "github_repo" {
  type        = string
  description = "GitHub repository (owner/name) allowed to use Workload Identity Federation."
}

variable "service_name" {
  type        = string
  description = "Cloud Run service name."
}

variable "artifact_registry_repo" {
  type        = string
  description = "Artifact Registry Docker repository ID."
}

variable "firestore_prefix" {
  type        = string
  description = "Firestore collection prefix used by SchoolBell."
}

variable "oauth_redirect_uri" {
  type        = string
  description = "Production OAuth redirect URI."
}

variable "gemini_model" {
  type        = string
  description = "Gemini model used for newsletter extraction."
}

variable "calendar_timezone" {
  type        = string
  description = "IANA timezone used for calendar dates and quota day buckets."
}

variable "max_daily_gemini_calls" {
  type        = number
  description = "Daily Gemini call cap enforced by QuotaBreaker."
}

variable "trusted_proxy_hops" {
  type        = number
  description = "Number of trusted fronting proxy hops for client IP extraction."
}

variable "trusted_proxy_cidrs" {
  type        = string
  default     = null
  description = "Optional comma-separated trusted proxy CIDR override. Defaults to config/trusted_proxy_cidrs.txt."
}

variable "scanner_ban_enabled" {
  type        = bool
  description = "Enable in-process scanner IP banning."
}

variable "image_tag" {
  type        = string
  description = "Immutable container image tag (GitHub commit SHA) to deploy to Cloud Run."
}
