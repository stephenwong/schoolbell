variable "project_id" {
  type        = string
  description = "Google Cloud project ID."

  validation {
    condition     = length(trimspace(var.project_id)) > 0 && can(regex("^[a-z0-9-]+$", var.project_id))
    error_message = "project_id must be a non-empty lowercase project ID."
  }
}

variable "region" {
  type        = string
  description = "Primary Google Cloud region."

  validation {
    condition     = length(trimspace(var.region)) > 0
    error_message = "region must not be empty."
  }
}

variable "github_repo" {
  type        = string
  description = "GitHub repository (owner/name) allowed to use Workload Identity Federation."

  validation {
    condition     = can(regex("^[^/\\s]+/[^/\\s]+$", var.github_repo))
    error_message = "github_repo must be in owner/name form."
  }
}

variable "service_name" {
  type        = string
  description = "Cloud Run service name."

  validation {
    condition     = length(trimspace(var.service_name)) > 0
    error_message = "service_name must not be empty."
  }
}

variable "artifact_registry_repo" {
  type        = string
  description = "Artifact Registry Docker repository ID."

  validation {
    condition     = length(trimspace(var.artifact_registry_repo)) > 0
    error_message = "artifact_registry_repo must not be empty."
  }
}

variable "firestore_prefix" {
  type        = string
  description = "Firestore collection prefix used by SchoolBell."

  validation {
    condition     = can(regex("^[a-zA-Z0-9_-]*$", var.firestore_prefix))
    error_message = "firestore_prefix may contain only letters, digits, underscores, and hyphens (mirrors Config)."
  }
}

variable "oauth_redirect_uri" {
  type        = string
  description = "Production OAuth redirect URI."

  validation {
    condition     = can(regex("^https://[^/\\s]+", var.oauth_redirect_uri))
    error_message = "oauth_redirect_uri must be an https:// URL with a host in production (mirrors Config)."
  }
}

variable "gemini_model" {
  type        = string
  description = "Gemini model used for newsletter extraction."

  validation {
    condition     = can(regex("^[a-zA-Z0-9._-]+$", var.gemini_model))
    error_message = "gemini_model may contain only letters, digits, dots, underscores, and hyphens (mirrors Config)."
  }
}

variable "gemini_decision_model" {
  type        = string
  description = "Gemini model used by the Decisions stage (mirrors the GEMINI_MODEL knob)."

  validation {
    condition     = can(regex("^[a-zA-Z0-9._-]+$", var.gemini_decision_model))
    error_message = "gemini_decision_model may contain only letters, digits, dots, underscores, and hyphens (mirrors Config)."
  }
}

variable "calendar_timezone" {
  type        = string
  description = "IANA timezone used for calendar dates and quota day buckets."

  validation {
    condition     = can(regex("^[A-Za-z_]+(/[A-Za-z0-9_+\\-/]+)*$", var.calendar_timezone))
    error_message = "calendar_timezone must be an IANA timezone name such as Australia/Sydney (Config validates it against the tz database)."
  }
}

variable "max_daily_gemini_calls" {
  type        = number
  description = "Daily Gemini call cap enforced by QuotaBreaker."

  validation {
    condition     = var.max_daily_gemini_calls == floor(var.max_daily_gemini_calls) && var.max_daily_gemini_calls > 0 && var.max_daily_gemini_calls <= 50
    error_message = "max_daily_gemini_calls must be a whole number between 1 and 50 in production (mirrors Config)."
  }
}

variable "trusted_proxy_hops" {
  type        = number
  description = "Number of trusted fronting proxy hops for client IP extraction."

  validation {
    condition     = var.trusted_proxy_hops == floor(var.trusted_proxy_hops) && var.trusted_proxy_hops >= 1 && var.trusted_proxy_hops <= 5
    error_message = "trusted_proxy_hops must be a whole number between 1 and 5 (mirrors Config)."
  }
}

variable "trusted_proxy_cidrs" {
  type        = string
  default     = null
  description = "Optional comma-separated trusted proxy CIDR override. Defaults to config/trusted_proxy_cidrs.txt."

  validation {
    condition = var.trusted_proxy_cidrs == null ? true : (
      length(trimspace(var.trusted_proxy_cidrs)) > 0 &&
      anytrue([for cidr in split(",", var.trusted_proxy_cidrs) : length(trimspace(cidr)) > 0]) &&
      alltrue([for cidr in split(",", var.trusted_proxy_cidrs) : trimspace(cidr) == "" ? true : can(cidrhost(trimspace(cidr), 0))])
    )
    error_message = "trusted_proxy_cidrs must be null or a non-blank comma-separated list of valid CIDRs; an empty string is not a fallback (mirrors Config)."
  }
}

variable "scanner_ban_enabled" {
  type        = bool
  description = "Enable in-process scanner IP banning."
}

variable "image_tag" {
  type        = string
  description = "Immutable container image tag (GitHub commit SHA) to deploy to Cloud Run."

  validation {
    condition     = length(trimspace(var.image_tag)) > 0
    error_message = "image_tag must not be empty."
  }
}

variable "deploy_run" {
  type        = string
  default     = "manual"
  description = "Which try at a deploy this is (GitHub run ID and attempt), so that every try starts a new copy of the app."

  validation {
    condition     = can(regex("^[a-z0-9_-]{1,63}$", var.deploy_run))
    error_message = "deploy_run is used as a Cloud Run label: 1 to 63 lowercase letters, digits, dashes or underscores."
  }
}
