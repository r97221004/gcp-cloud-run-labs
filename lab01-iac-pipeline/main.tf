# a. Enable required Google APIs
resource "google_project_service" "apis" {
  for_each = toset(var.apis)

  project = var.project_id
  service = each.value

  # Keep the API enabled on `terraform destroy`: other resources in the project may still depend on it
  disable_on_destroy = false
}

# b. Service account that Cloud Run services run as (runtime identity)
resource "google_service_account" "cloud_run" {
  project = var.project_id

  # The env length limit in variables.tf is derived from this prefix/suffix (SA ID max 30 chars);
  # if you change "cloud-run-" or "-sa", update the env validation too
  account_id   = "cloud-run-${var.env}-sa"
  display_name = "Cloud Run runtime SA (${var.env})"
  description  = "Runtime identity for Cloud Run services in ${var.env}. Managed by Terraform (lab01)."

  # Creating a service account needs the IAM API to be enabled first
  depends_on = [google_project_service.apis]
}

# c. Let a personal user account invoke Cloud Run services (project-wide, no service exists yet)
resource "google_project_iam_member" "user_run_invoker" {
  project = var.project_id
  role    = "roles/run.invoker"

  # The "user:" prefix is added here, so the invoker_user_email validation in variables.tf rejects ":";
  # if you change this to take a full member (e.g. group:...), update that validation too
  member = "user:${var.invoker_user_email}"

  # Reading/writing the project IAM policy needs the Cloud Resource Manager API enabled first
  depends_on = [google_project_service.apis]
}
