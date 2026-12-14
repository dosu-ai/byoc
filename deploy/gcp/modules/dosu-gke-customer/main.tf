# Both of the customer's bootstraps for Dosu on GKE, in one apply:
# dosu-gcp-bootstrap (dosu-manager, the workloads' accounts and their Workload
# Identity bindings, the license key's write grant, the state bucket, Binary
# Authorization) and dosu-k8s-bootstrap (the namespace, dosu-manager's Role,
# the admission policies, the SecretStore). The second takes the first's gke
# output, so it waits for it.

locals {
  # The base module's repository, which proxies ghcr.io and which the
  # platform stack makes: the only one the installation's pods may run images from, unless
  # you mirror.
  image_repository = coalesce(var.image_repository, "${var.region}-docker.pkg.dev/${var.project_id}/${var.name}-images/dosu-ai/dosu-adx")
}

module "gcp" {
  source = "../dosu-gcp-bootstrap"

  name                 = var.name
  project_id           = var.project_id
  region               = var.region
  dosu_service_account = var.dosu_service_account
  dosu_access          = var.dosu_access

  support_window_expires      = var.support_window_expires
  support_window_log_location = var.support_window_log_location

  runtime = "gke"
  gke = {
    cluster_name         = var.cluster_name
    cluster_location     = var.cluster_location
    namespace            = var.namespace
    pull_mode            = var.pull_mode
    node_service_account = var.node_service_account
  }

  binauthz_policy           = var.binauthz_policy
  binauthz_attestors        = var.binauthz_attestors
  binauthz_enforcement_mode = var.binauthz_enforcement_mode
  shared_vpc_subnets        = var.shared_vpc_subnets
  create_kms_key            = var.create_kms_key
  kms_key_id                = var.kms_key_id
  vertex_ai_access          = var.vertex_ai_access
  labels                    = var.labels
}

module "k8s" {
  source = "../../../k8s/modules/dosu-k8s-bootstrap"

  name                        = module.gcp.gke.name
  namespace                   = module.gcp.gke.namespace
  manager_group               = null
  manager_user                = module.gcp.gke.manager_user
  secrets_provider            = "external-secrets"
  secret_store_provider       = module.gcp.gke.secret_store_provider
  service_account_annotations = module.gcp.gke.service_account_annotations
  gateway_api                 = true
  # The Gateway's GKE policies: its health check, timeout, Cloud Armor and
  # TLS policy, which the chart makes beside it.
  extra_manager_rules = [{
    api_groups = ["networking.gke.io"]
    resources  = ["healthcheckpolicies", "gcpbackendpolicies", "gcpgatewaypolicies"]
  }]
  image_repository = local.image_repository
  admission_mode   = var.admission_mode
}
