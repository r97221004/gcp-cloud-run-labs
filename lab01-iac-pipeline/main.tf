# a. Enable required Google APIs
resource "google_project_service" "apis" {
  for_each = toset(var.apis)

  project = var.project_id
  service = each.value

  # Keep the API enabled on `terraform destroy`: other resources in the project may still depend on it
  disable_on_destroy = false
}
