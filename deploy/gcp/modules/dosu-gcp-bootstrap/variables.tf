variable "name" {
  description = "What the installation's resources are named after: the service accounts (NAME-manager, NAME-api…), the custom roles (nameManager), the secrets (NAME-…), the buckets' default names, the KMS key ring and the namespace on GKE. Dosu's stacks read it from the bootstrap output. Installations made before the rename to Dosu keep \"adx\": changing it replaces all of them."
  type        = string
  default     = "dosu"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,9}$", var.name))
    error_message = "name must be 2 to 10 lowercase letters and digits, starting with a letter."
  }
}

variable "project_id" {
  description = "The GCP project dedicated to Dosu. Nothing else should run in it: the bootstrap sets its Binary Authorization policy and enables services."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be a GCP project ID: 6 to 30 lowercase letters, digits and hyphens, starting with a letter."
  }
}

variable "region" {
  description = "The region Dosu runs in. The state bucket is created there."
  type        = string
}

variable "dosu_service_account" {
  description = "Dosu's control-plane service account. It gets roles/iam.serviceAccountTokenCreator on dosu-manager and nothing else. Dosu gives you this value."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9-]+@[a-z0-9-]+\\.iam\\.gserviceaccount\\.com$", var.dosu_service_account))
    error_message = "dosu_service_account must be a service account email ending in .iam.gserviceaccount.com."
  }
}

variable "dosu_access" {
  description = "Whether Dosu can act as dosu-manager. Set to false and apply to revoke Dosu's access; set back to true to restore it. Everything else stays in place either way."
  type        = bool
  default     = true
}

variable "runtime" {
  description = "Where the installation's containers run: \"cloudrun\" (option B), or \"gke\" (option C), your own GKE cluster with the installation's Helm chart (set gke)."
  type        = string
  default     = "cloudrun"

  validation {
    condition     = contains(["cloudrun", "gke"], var.runtime)
    error_message = "runtime must be \"cloudrun\" or \"gke\"."
  }
}

variable "gke" {
  description = <<-EOT
    With runtime = "gke": the cluster Dosu runs in, which must be in this
    project: its Gateway makes the load balancer here, from the address,
    certificate and Cloud Armor policy the base module makes. It needs
    Workload Identity Federation for GKE (pool PROJECT_ID.svc.id.goog), the
    Gateway API, and a VPC that Cloud SQL's private IP can join (this
    project's, or a Shared VPC host's).
    - cluster_location: its region or zone.
    - namespace: the installation's namespace (dosu-k8s-bootstrap's). Null: name.
    - pull_mode: your own Argo CD or Flux installs the chart, and dosu-manager
      gets no access to the cluster.
    - node_service_account: the service account the cluster's nodes run as.
      It gets roles/artifactregistry.reader on this project, so the nodes
      can pull the installation's image (and read the project's other Artifact Registry
      repositories). A mirror in another project needs its own grant. Null
      if they already can.
    The cluster must exist first: the bootstrap reads it, and the Workload
    Identity bindings need the pool its first cluster creates.
  EOT
  type = object({
    cluster_name         = string
    cluster_location     = string
    namespace            = optional(string)
    pull_mode            = optional(bool, false)
    node_service_account = optional(string)
  })
  default = null

  validation {
    condition     = var.gke == null || try(var.gke.namespace, null) == null || can(regex("^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$", var.gke.namespace))
    error_message = "gke.namespace must be a DNS label."
  }
}

variable "binauthz_attestors" {
  description = "Dosu's Binary Authorization attestors, as projects/PROJECT/attestors/NAME. Only images one of them has attested can run. Dosu gives you this value. Needed unless binauthz_policy is false."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for a in var.binauthz_attestors : can(regex("^projects/[a-z][a-z0-9-]+/attestors/[A-Za-z0-9_-]+$", a))])
    error_message = "Each of binauthz_attestors must be projects/PROJECT/attestors/NAME."
  }
}

variable "binauthz_policy" {
  description = "Set the project's Binary Authorization policy, so only images Dosu's attestors signed run. It replaces the project's whole policy, every cluster's rules in it and not only the installation's. On GKE you may set this to false to keep a policy of your own (add Dosu's attestors to it yourself), or none, and check the image's cosign signature instead. Cloud Run needs it."
  type        = bool
  default     = true
}

variable "binauthz_enforcement_mode" {
  description = "ENFORCED_BLOCK_AND_AUDIT_LOG blocks unattested images. DRYRUN_AUDIT_LOG_ONLY only logs them, for a first trial."
  type        = string
  default     = "ENFORCED_BLOCK_AND_AUDIT_LOG"

  validation {
    condition     = contains(["ENFORCED_BLOCK_AND_AUDIT_LOG", "DRYRUN_AUDIT_LOG_ONLY"], var.binauthz_enforcement_mode)
    error_message = "binauthz_enforcement_mode must be ENFORCED_BLOCK_AND_AUDIT_LOG or DRYRUN_AUDIT_LOG_ONLY."
  }
}

variable "require_binauthz_on_cloud_run" {
  description = "Set the project's run.allowedBinaryAuthorizationPolicies org policy, so no Cloud Run service, job or worker pool can run without the Binary Authorization check. Cloud Run applies the check only to resources that ask for it, so without this policy the check is Dosu's choice, not yours. Needs roles/orgpolicy.policyAdmin. Set to false only if the policy is already enforced on a parent folder or the organization."
  type        = bool
  default     = true
}

variable "invoker_access" {
  description = <<-EOT
    How the load balancer, which presents no identity, gets past Cloud Run's
    invoker check. Either way the services' ingress admits only the load
    balancer and your VPC, so the same requests reach them.
    - "check_off": the services run with the invoker check off. The bootstrap
      exempts the project from run.managed.requireInvokerIam, which needs
      roles/orgpolicy.policyAdmin.
    - "all_users": the check stays on and allUsers may invoke the services.
      Domain restricted sharing (iam.allowedPolicyMemberDomains) must allow
      allUsers in this project; the bootstrap doesn't change it.
    Pick the one your organization's policies allow. With neither policy
    enforced, either works.
  EOT
  type        = string
  default     = "check_off"

  validation {
    condition     = contains(["check_off", "all_users"], var.invoker_access)
    error_message = "invoker_access must be \"check_off\" or \"all_users\"."
  }
}

variable "shared_vpc_subnets" {
  description = "Subnets of a Shared VPC host project Dosu runs in, if any. dosu-manager and the Cloud Run service agent get roles/compute.networkUser on these subnets only. Empty when the installation has its own VPC."
  type = list(object({
    project = string
    region  = string
    name    = string
  }))
  default = []
}

variable "create_kms_key" {
  description = "Create a CMEK key for Dosu in this project (key ring adx, key adx-cmek, rotated every 90 days). It encrypts the state bucket, Cloud SQL, the session bucket, the secrets and the image repository. Leave false to use kms_key_id, or neither for Google-managed encryption."
  type        = bool
  default     = false
}

variable "kms_key_id" {
  description = "Your own Cloud KMS key for CMEK, as projects/P/locations/L/keyRings/R/cryptoKeys/K, in the same location as the region. Encrypts the state bucket, and the bootstrap lets Cloud SQL, GCS, Secret Manager and Artifact Registry use it. Null for none, or with create_kms_key."
  type        = string
  default     = null

  validation {
    condition     = var.kms_key_id == null || can(regex("^projects/[^/]+/locations/[^/]+/keyRings/[^/]+/cryptoKeys/[^/]+$", var.kms_key_id))
    error_message = "kms_key_id must be projects/P/locations/L/keyRings/R/cryptoKeys/K."
  }
}

variable "state_bucket_name" {
  description = "Name of the bucket for the installation's OpenTofu state. Defaults to PROJECT_ID-adx-tofu-state."
  type        = string
  default     = null
}

variable "session_bucket_name" {
  description = "Name of the bucket seshi stores sessions in. The base module creates it; the bootstrap grants seshi and seshi-worker access to this name only. Defaults to PROJECT_ID-adx-sessions."
  type        = string
  default     = null
}

variable "search_bucket_name" {
  description = "Name of the bucket seshi stores its LanceDB search index in. The base module creates it; the bootstrap grants seshi and seshi-sql read access and seshi-worker write access to this name only. Defaults to PROJECT_ID-adx-search."
  type        = string
  default     = null
}

variable "labels" {
  description = "Labels for the resources the bootstrap creates."
  type        = map(string)
  default     = {}
}

variable "vertex_ai_access" {
  description = "Let the API and the worker call models on Vertex AI in this project as their own service accounts (roles/aiplatform.user), and turn the Vertex AI API on. Set it when Dosu reaches its models or embeddings on Vertex AI (the app module's llm.provider = \"vertex\"). Enabling each partner model (Claude, OpenAI's) in Model Garden is yours to do: it accepts the model's terms."
  type        = bool
  default     = false
}

variable "support_window_expires" {
  description = "Open a support window until this time, as an RFC 3339 timestamp such as \"2026-12-12T17:00:00Z\", at most 7 days ahead: dosu-manager may read the installation's workloads' logs, through a log view on the _Default bucket that holds only theirs (roles/logging.viewAccessor on it), until then, and nothing else changes. Null keeps it closed. It closes by itself at that time; set it back to null and apply to close it early."
  type        = string
  default     = null

  validation {
    condition     = var.support_window_expires == null || can(timecmp(var.support_window_expires, "2000-01-01T00:00:00Z"))
    error_message = "support_window_expires must be an RFC 3339 timestamp, such as \"2026-12-12T17:00:00Z\"."
  }
}

variable "support_window_log_location" {
  description = "Where the project's _Default log bucket is: \"global\" unless your organization or folder sets a default storage location for Cloud Logging, which creates it in that region (gcloud logging buckets list --project PROJECT shows it). The support window's log view goes in that bucket."
  type        = string
  default     = "global"

  validation {
    condition     = can(regex("^[a-z0-9-]+$", var.support_window_log_location))
    error_message = "support_window_log_location must be a location such as global, us or europe-west1."
  }
}
