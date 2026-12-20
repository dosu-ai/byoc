output "name" {
  description = "What the installation's resources are named after. Dosu's stacks take it from here (bootstrap.name)."
  value       = var.name
}

output "project_id" {
  description = "The Dosu project."
  value       = var.project_id
}

output "region" {
  description = "The region Dosu runs in."
  value       = var.region
}

output "project_number" {
  description = "The Dosu project's number."
  value       = local.project_number
}

output "manager_service_account" {
  description = "The account Dosu acts as. Send this to Dosu."
  value       = google_service_account.manager.email
}

output "state_bucket" {
  description = "The bucket for the installation's OpenTofu state. Send this to Dosu."
  value       = google_storage_bucket.state.name
}

output "session_bucket" {
  description = "The name seshi's session bucket must have; the base module creates it."
  value       = local.session_bucket_name
}

output "search_bucket" {
  description = "The name seshi's LanceDB search index bucket must have; the base module creates it."
  value       = local.search_bucket_name
}

output "runtime_service_accounts" {
  description = "Email of each runtime account, by workload."
  value       = { for name, account in google_service_account.runtime : name => account.email }
}

output "kms_key_id" {
  description = "The CMEK key the installation's data is encrypted with, or null. The base module takes it as kms_key_id."
  value       = local.kms_key_id
}

output "binauthz_policy" {
  description = "Whether the bootstrap set the project's Binary Authorization policy."
  value       = var.binauthz_policy
}

output "binauthz_service_agent" {
  description = "This project's Binary Authorization service agent. Dosu lets it verify attestations by its attestors; send this to Dosu."
  value       = "service-${local.project_number}@gcp-sa-binaryauthorization.iam.gserviceaccount.com"
}

output "invoker_access" {
  description = "How the load balancer gets past Cloud Run's invoker check; the runtime module follows it."
  value       = var.invoker_access
}

output "runtime" {
  description = "Where the installation's containers run."
  value       = var.runtime
}

output "gke" {
  description = "With runtime = \"gke\": what dosu-k8s-bootstrap and the app stack need. manager_user is dosu-k8s-bootstrap's manager_user (null in pull mode); secret_store_provider and service_account_annotations are its inputs of the same names."
  value = local.gke ? {
    cluster_project  = var.project_id
    cluster_location = var.gke.cluster_location
    cluster_name     = var.gke.cluster_name
    name             = var.name
    namespace        = local.namespace
    pull_mode        = var.gke.pull_mode
    # Spelled out rather than read from the account, so it is known at plan
    # time: dosu-k8s-bootstrap counts its RoleBinding on whether it is null.
    manager_user                = var.gke.pull_mode ? null : "${google_service_account.manager.account_id}@${var.project_id}.iam.gserviceaccount.com"
    secrets_service_account     = google_service_account.runtime["secrets"].email
    secret_store_provider       = local.secret_store_provider
    service_account_annotations = local.service_account_annotations
  } : null
}

output "manager_writable_secrets" {
  description = "The secrets dosu-manager may add versions to, and read none: the license key, which Dosu writes itself."
  value       = [local.license_secret]
}

output "support_window" {
  description = "Until when dosu-manager may read the installation's workloads' logs, and the log view it reads them through, or null when the window is closed."
  value       = local.support_window_open ? { expires = var.support_window_expires, view = local.support_view } : null
}
