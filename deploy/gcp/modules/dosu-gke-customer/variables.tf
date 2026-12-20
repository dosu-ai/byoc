variable "project_id" {
  description = "The GCP project for Dosu, which holds the GKE cluster. Keep it the installation's alone: the bootstrap enables services, and by default sets the project's Binary Authorization policy."
  type        = string
}

variable "region" {
  description = "The region Dosu runs in: the cluster's, or the region of a zonal cluster's zone. The state bucket and the installation's image repository are made there."
  type        = string
}

variable "dosu_service_account" {
  description = "Dosu's control-plane service account. It may mint tokens for dosu-manager and nothing else. Dosu gives you this value."
  type        = string
}

variable "dosu_access" {
  description = "Whether Dosu can act as dosu-manager. Set to false and apply to revoke Dosu's access; the installation keeps running."
  type        = bool
  default     = true
}

variable "cluster_name" {
  description = "Your GKE cluster, in this project, with Workload Identity Federation for GKE and the Gateway API. It must exist before the apply."
  type        = string
}

variable "cluster_location" {
  description = "The cluster's region, or zone for a zonal cluster."
  type        = string
}

variable "name" {
  description = "What the installation's resources and Kubernetes objects are named after (dosu-gcp-bootstrap's and dosu-k8s-bootstrap's name). Installations made before the rename to Dosu keep \"adx\"."
  type        = string
  default     = "dosu"
}

variable "namespace" {
  description = "The installation's namespace, which this makes. Null: name."
  type        = string
  default     = null
}

variable "pull_mode" {
  description = "Your own Argo CD or Flux installs the Dosu Helm chart. When true, dosu-manager gets no cluster viewer IAM role and no Kubernetes Role/RoleBinding in the cluster."
  type        = bool
  default     = false
}

variable "node_service_account" {
  description = "The service account the cluster's nodes run as. It may then pull the installation's image, and read every Artifact Registry repository in this project. A mirror in another project needs its own grant. Null if the nodes can already pull."
  type        = string
  default     = null
}

variable "binauthz_policy" {
  description = "Set the project's Binary Authorization policy to Dosu's attestors. It replaces the project's whole policy, every cluster's rules in it. false: leave it alone (keep your own, or none) and verify the image's cosign signature instead."
  type        = bool
  default     = true
}

variable "binauthz_attestors" {
  description = "Dosu's Binary Authorization attestors, as projects/PROJECT/attestors/NAME. Dosu gives you this value. Needed unless binauthz_policy is false."
  type        = list(string)
  default     = []
}

variable "binauthz_enforcement_mode" {
  description = "ENFORCED_BLOCK_AND_AUDIT_LOG blocks unattested images; DRYRUN_AUDIT_LOG_ONLY only logs them."
  type        = string
  default     = "ENFORCED_BLOCK_AND_AUDIT_LOG"
}

variable "image_repository" {
  description = "The only repository the installation's pods may run images from, without a tag. Null: the base module's, REGION-docker.pkg.dev/PROJECT/adx-images/dosu-ai/dosu-adx, which proxies ghcr.io. Set it to your mirror if you have one."
  type        = string
  default     = null
}

variable "admission_mode" {
  description = "\"warn\" admits a pod that breaks the installation's admission policies, and warns and audit-logs it; \"deny\" refuses it. Start with warn, then deny after a clean upgrade."
  type        = string
  default     = "warn"
}

variable "shared_vpc_subnets" {
  description = "Subnets of a Shared VPC host project the cluster runs in, if any: dosu-manager gets roles/compute.networkUser on these only."
  type = list(object({
    project = string
    region  = string
    name    = string
  }))
  default = []
}

variable "create_kms_key" {
  description = "Create a CMEK key for the installation's data in this project. Leave false to use kms_key_id, or neither for Google-managed encryption."
  type        = bool
  default     = false
}

variable "kms_key_id" {
  description = "Your own Cloud KMS key for the installation's data, as projects/P/locations/L/keyRings/R/cryptoKeys/K."
  type        = string
  default     = null
}

variable "vertex_ai_access" {
  description = "Let the API and the worker call models on Vertex AI in this project as their own service accounts, through Workload Identity (dosu-gcp-bootstrap's vertex_ai_access). Set it when Dosu's app stack sets llm.provider = \"vertex\". Enabling each partner model (Claude, OpenAI's) in Model Garden is yours to do."
  type        = bool
  default     = false
}

variable "labels" {
  description = "Labels for the GCP resources this creates."
  type        = map(string)
  default     = {}
}

variable "support_window_expires" {
  description = "Open a support window until this time, as an RFC 3339 timestamp such as \"2026-12-12T17:00:00Z\", at most 7 days ahead: dosu-manager may read the installation's containers' logs, through a log view that holds only theirs, until then. Null keeps it closed; it closes by itself at that time. See dosu-gcp-bootstrap's support.tf."
  type        = string
  default     = null
}

variable "support_window_log_location" {
  description = "Where the project's _Default log bucket is: \"global\" unless your organization sets a default storage location for Cloud Logging (gcloud logging buckets list --project PROJECT shows it)."
  type        = string
  default     = "global"
}
