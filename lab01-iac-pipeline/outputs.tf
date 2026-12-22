# Outputs are read by the README verification commands (terraform output -raw / -json)
# and by later labs; renaming one means updating those references too.

output "project_id" {
  description = "Project ID the resources are created in"
  # Taken from a resource (not var.project_id) so it reflects what was actually created
  value = google_service_account.cloud_run.project
}

output "region" {
  description = "Default region"
  # No lab01 resource is regional, so this can only come from the variable
  value = var.region
}

output "enabled_apis" {
  description = "Google APIs enabled and managed by Terraform"
  # sort() keeps the order fixed without relying on Terraform's internal iteration order
  value = sort([for s in google_project_service.apis : s.service])
}

output "cloud_run_service_account_email" {
  description = "Email of the Cloud Run runtime service account"
  value       = google_service_account.cloud_run.email
}

output "run_invoker_member" {
  description = "IAM member granted roles/run.invoker (user:<email>)"
  value       = google_project_iam_member.user_run_invoker.member
}
