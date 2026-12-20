# Dosu puts the license key it issues straight into dosu-license-key, so the
# key never passes through you. dosu-manager may add versions to that one
# secret, and read none: Dosu knows the key anyway, so writing it can only
# break the installation, not reveal anything. Not in dosuManager, which
# withholds secretmanager.versions.add (guardrails.tf), but this predefined
# role on the project, under a condition that names the secret exactly.
#
# On the project rather than on the secret because the base module, in the
# platform stack, creates the secret after this. The condition matches the
# secret, and its versions by their trailing slash.

locals {
  license_secret = "projects/${local.project_number}/secrets/${local.secret_prefix}license-key"
}

resource "google_project_iam_member" "manager_license_writer" {
  project = var.project_id
  role    = "roles/secretmanager.secretVersionAdder"
  member  = google_service_account.manager.member

  condition {
    title       = "ADX license key only"
    description = "Dosu writes the license key it issued; it can't read it or write any other secret."
    expression  = "resource.name == \"${local.license_secret}\" || resource.name.startsWith(\"${local.license_secret}/\")"
  }

  depends_on = [google_project_service.this]
}
