# runtime = "gke": the installation's chart in your GKE cluster. Each workload that calls
# Google's APIs runs as its Kubernetes ServiceAccount (dosu-k8s-bootstrap
# makes them), which Workload Identity Federation for GKE maps to the
# account of the same name here. dosu-manager gets the cluster's address and
# nothing else from IAM: what it may do in the cluster is dosu-k8s-bootstrap's
# Role, bound to dosu-manager's email.

locals {
  # The Kubernetes ServiceAccount each account here is for.
  service_accounts = local.gke ? merge({
    seshi        = "${var.name}-seshi"
    seshi_worker = "${var.name}-seshi-worker"
    migrate      = "${var.name}-migrate"
    secrets      = "${var.name}-secrets"
    }, var.vertex_ai_access ? {
    api    = "${var.name}-api"
    worker = "${var.name}-worker"
  } : {}) : {}

  workload_pool = "${var.project_id}.svc.id.goog"

  # dosu-k8s-bootstrap's secret_store_provider: the External Secrets Operator
  # reads Secret Manager as dosu-secrets, through Workload Identity. ESO asks
  # for a token for that ServiceAccount, whose annotation names the account.
  secret_store_provider = local.gke ? {
    gcpsm = {
      projectID = var.project_id
      auth = {
        workloadIdentity = {
          clusterLocation   = var.gke.cluster_location
          clusterName       = var.gke.cluster_name
          clusterProjectID  = var.project_id
          serviceAccountRef = { name = local.service_accounts.secrets }
        }
      }
    }
  } : null

  # dosu-k8s-bootstrap's service_account_annotations, by ServiceAccount name
  # without the adx- prefix.
  service_account_annotations = {
    for name, ksa in local.service_accounts : trimprefix(ksa, "${var.name}-") => {
      "iam.gke.io/gcp-service-account" = google_service_account.runtime[name].email
    }
  }
}

# The cluster, read to stop the plan on what would otherwise fail later and
# further from its cause: no cluster yet (the Workload Identity bindings fail
# with a bare "Permission 'iam.serviceAccounts.setIamPolicy' denied", since
# the project's pool doesn't exist), Workload Identity off, or no Gateway API
# (the installation's load balancer is a Gateway).
data "google_container_cluster" "this" {
  count = local.gke ? 1 : 0

  project  = var.project_id
  location = var.gke.cluster_location
  name     = var.gke.cluster_name

  lifecycle {
    postcondition {
      condition     = try(self.workload_identity_config[0].workload_pool, "") == local.workload_pool
      error_message = "The cluster ${var.gke.cluster_name} must exist, in this project, with Workload Identity Federation for GKE on (pool ${local.workload_pool}): gcloud container clusters update ${var.gke.cluster_name} --location ${var.gke.cluster_location} --workload-pool ${local.workload_pool}"
    }
    postcondition {
      condition     = !contains(["", "CHANNEL_DISABLED"], try(self.gateway_api_config[0].channel, ""))
      error_message = "The cluster ${var.gke.cluster_name} needs the Gateway API: gcloud container clusters update ${var.gke.cluster_name} --location ${var.gke.cluster_location} --gateway-api standard"
    }
  }
}

resource "google_service_account_iam_member" "workload_identity" {
  for_each = local.service_accounts

  service_account_id = google_service_account.runtime[each.key].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${local.workload_pool}[${local.namespace}/${each.value}]"

  depends_on = [data.google_container_cluster.this]
}

# Lets the cluster's nodes pull the installation's image. On the project, since the
# repository comes later, so the nodes can read every Artifact Registry
# repository in it: Artifact Registry gives IAM Conditions no resource.name,
# and a condition on the repository's name never grants.
resource "google_project_iam_member" "node_image_reader" {
  count = local.gke && try(var.gke.node_service_account, null) != null ? 1 : 0

  project = var.project_id
  role    = "roles/artifactregistry.reader"
  member  = "serviceAccount:${var.gke.node_service_account}"

  depends_on = [google_project_service.this]
}

# Lets dosu-manager read the cluster's endpoint and CA (container.clusters.get
# and list), which the app stack's Helm provider needs. A predefined role,
# not dosuManager: no container.* permission may go in that (guardrails.tf). It grants nothing in
# the cluster: GKE checks dosu-k8s-bootstrap's Role for that. Not in pull mode,
# where dosu-manager never reaches the cluster.
resource "google_project_iam_member" "manager_cluster_viewer" {
  count = local.gke && !try(var.gke.pull_mode, false) ? 1 : 0

  project = var.project_id
  role    = "roles/container.clusterViewer"
  member  = google_service_account.manager.member

  depends_on = [google_project_service.this]
}
