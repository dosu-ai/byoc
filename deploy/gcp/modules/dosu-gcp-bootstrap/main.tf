data "google_project" "this" {
  project_id = var.project_id
}

locals {
  project_number      = data.google_project.this.number
  state_bucket_name   = coalesce(var.state_bucket_name, "${var.project_id}-${var.name}-tofu-state")
  session_bucket_name = coalesce(var.session_bucket_name, "${var.project_id}-${var.name}-sessions")
  search_bucket_name  = coalesce(var.search_bucket_name, "${var.project_id}-${var.name}-search")
  labels              = merge({ "managed-by" = "dosu-gcp-bootstrap" }, var.labels)

  # runtime = "gke" with its cluster. Both are checked together below, so a
  # missing gke fails the plan rather than a lookup.
  gke       = var.runtime == "gke" && var.gke != null
  namespace = local.gke ? coalesce(var.gke.namespace, var.name) : null

  # Custom role IDs are camelCase: dosuManager, or adxManager for an
  # installation made before the rename.
  role_prefix     = replace(var.name, "-", "_")
  manager_role_id = "${local.role_prefix}Manager"

  # Every API Dosu uses, enabled here so dosu-manager never needs
  # serviceusage.services.enable.
  services = sort(distinct(concat([
    "artifactregistry.googleapis.com",
    "binaryauthorization.googleapis.com",
    "certificatemanager.googleapis.com",
    "cloudkms.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    "cloudtrace.googleapis.com",
    "compute.googleapis.com",
    "containeranalysis.googleapis.com",
    "dns.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "logging.googleapis.com",
    "monitoring.googleapis.com",
    "orgpolicy.googleapis.com",
    "secretmanager.googleapis.com",
    "servicenetworking.googleapis.com",
    "serviceusage.googleapis.com",
    "sqladmin.googleapis.com",
    "storage.googleapis.com",
  ], local.runtime_services[var.runtime], var.vertex_ai_access ? ["aiplatform.googleapis.com"] : [])))

  runtime_services = {
    cloudrun = ["run.googleapis.com"]
    gke      = ["container.googleapis.com"]
  }
}

resource "google_project_service" "this" {
  for_each = toset(local.services)

  project = var.project_id
  service = each.value

  # Removing the bootstrap leaves the APIs on: turning one off can break
  # whatever else uses it.
  disable_on_destroy = false
}

# The identity Dosu acts as. It has no keys; Dosu's control-plane account
# mints short-lived tokens for it.
resource "google_service_account" "manager" {
  project      = var.project_id
  account_id   = "${var.name}-manager"
  display_name = "Dosu manager"
  description  = "Dosu manages the installation's infrastructure as this account. Created by dosu-gcp-bootstrap."

  depends_on = [google_project_service.this]

  lifecycle {
    precondition {
      condition     = (var.runtime == "gke") == (var.gke != null)
      error_message = "Set gke with runtime = \"gke\", and only then."
    }
    precondition {
      condition     = var.binauthz_policy || var.runtime == "gke"
      error_message = "Cloud Run needs the Binary Authorization policy: binauthz_policy = false is for GKE only."
    }
  }
}

resource "google_project_iam_custom_role" "manager" {
  project     = var.project_id
  role_id     = local.manager_role_id
  title       = "Dosu manager"
  description = "What Dosu may do to run the installation in this project. Created by dosu-gcp-bootstrap; see permissions.tf there."
  permissions = local.manager_permissions

  lifecycle {
    precondition {
      condition     = length(local.withheld_in_role) == 0
      error_message = "${local.manager_role_id} would hold withheld permissions: ${join(", ", local.withheld_in_role)}."
    }
    precondition {
      condition     = length(local.unexpected_set_iam_policy) == 0
      error_message = "${local.manager_role_id} would change IAM policies it must not: ${join(", ", local.unexpected_set_iam_policy)}."
    }
  }

  depends_on = [google_project_service.this]
}

resource "google_project_iam_member" "manager" {
  project = var.project_id
  role    = google_project_iam_custom_role.manager.name
  member  = google_service_account.manager.member
}

# Dosu's way in: its control-plane account may mint tokens for dosu-manager,
# and for no other account. Removing this binding (dosu_access = false)
# revokes Dosu's access.
resource "google_service_account_iam_member" "dosu_token_creator" {
  count = var.dosu_access ? 1 : 0

  service_account_id = google_service_account.manager.name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = "serviceAccount:${var.dosu_service_account}"
}
