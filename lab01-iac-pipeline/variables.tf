variable "project_id" {
  description = "GCP project ID for the dev environment"
  type        = string

  validation {
    # GCP project ID rule: 6-30 chars, lowercase letters, digits, hyphens; starts with a letter, does not end with a hyphen
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be 6-30 chars of lowercase letters, digits or hyphens, start with a letter and not end with a hyphen."
  }
}

variable "region" {
  description = "Default region for regional resources"
  type        = string
  default     = "asia-east1"

  validation {
    # Loose format check, e.g. asia-east1, us-central1, europe-west4
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]+$", var.region))
    error_message = "region must look like a GCP region, e.g. asia-east1."
  }
}

variable "env" {
  description = "Environment name, used in resource names (e.g. cloud-run-<env>-sa)"
  type        = string
  default     = "dev"

  validation {
    # Service account ID is 6-30 chars; "cloud-run-" + env + "-sa" leaves at most 17 chars for env
    condition     = can(regex("^[a-z][a-z0-9]{0,16}$", var.env))
    error_message = "env must be 1-17 lowercase letters or digits and start with a letter."
  }
}

variable "apis" {
  description = "Google APIs to enable"
  type        = list(string)
  default = [
    # Required by the lab
    "run.googleapis.com",
    "artifactregistry.googleapis.com",
    "cloudbuild.googleapis.com",
    "iam.googleapis.com",
    # Added: google_project_iam_member (Step 5) reads/writes the project IAM policy through this API,
    # and with an ADC quota project the API must be enabled in this project
    "cloudresourcemanager.googleapis.com",
  ]

  validation {
    condition     = length(var.apis) > 0 && alltrue([for api in var.apis : endswith(api, ".googleapis.com")])
    error_message = "apis must not be empty, and every entry must end with .googleapis.com."
  }

  validation {
    # main.tf uses toset(var.apis); duplicates would be merged silently and break the "apis + 2" resource count
    condition     = length(distinct(var.apis)) == length(var.apis)
    error_message = "apis must not contain duplicate entries."
  }
}

variable "invoker_user_email" {
  description = "Personal user account that may invoke Cloud Run services"
  type        = string

  validation {
    # ":" is excluded so a "user:" prefix is rejected (main.tf adds it)
    condition     = can(regex("^[^@:\\s]+@[^@:\\s]+\\.[^@:\\s]+$", var.invoker_user_email))
    error_message = "invoker_user_email must be a valid email address (without the user: prefix)."
  }

  validation {
    # This is granted as user:<email>; a service account email would be an invalid member
    condition     = !endswith(lower(var.invoker_user_email), ".gserviceaccount.com")
    error_message = "invoker_user_email must be a user account, not a service account email."
  }
}
