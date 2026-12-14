# The customer's side of Dosu on GKE, ready to apply from Cloud Shell
# (tutorial.md). It applies dosu-gke-customer from this checkout, at the
# release tag Cloud Shell cloned, as you: your own credentials, owner on the
# project and cluster-admin on the cluster. Copy terraform.tfvars.example to
# terraform.tfvars and fill it.

terraform {
  required_version = ">= 1.8"
  required_providers {
    google      = { source = "hashicorp/google", version = ">= 6.0" }
    google-beta = { source = "hashicorp/google-beta", version = ">= 6.0" }
    kubernetes  = { source = "hashicorp/kubernetes", version = ">= 2.36" }
  }
  # The state of your side stays in your project: tutorial.md makes the
  # bucket and passes it to tofu init.
  backend "gcs" {
    prefix = "adx-bootstrap"
  }
}

variable "name" {
  description = "What the installation's resources are named after: dosu-manager, dosu-api and so on. Set \"adx\" for an installation made before the rename."
  type        = string
  default     = "dosu"
}

variable "project_id" {
  type = string
}
variable "region" {
  type = string
}
variable "cluster_name" {
  type = string
}
variable "cluster_location" {
  type = string
}
variable "dosu_service_account" {
  type = string
}
variable "binauthz_policy" {
  type    = bool
  default = false
}
variable "binauthz_attestors" {
  type    = list(string)
  default = []
}
variable "node_service_account" {
  type    = string
  default = null
}
variable "image_repository" {
  type    = string
  default = null
}
variable "admission_mode" {
  type    = string
  default = "warn"
}
variable "dosu_access" {
  type    = bool
  default = true
}
variable "support_window_log_location" {
  type    = string
  default = "global"
}
variable "support_window_expires" {
  type    = string
  default = null
}
variable "namespace" {
  type    = string
  default = null
}
variable "binauthz_enforcement_mode" {
  type    = string
  default = "ENFORCED_BLOCK_AND_AUDIT_LOG"
}
variable "shared_vpc_subnets" {
  type = list(object({
    project = string
    region  = string
    name    = string
  }))
  default = []
}
variable "create_kms_key" {
  type    = bool
  default = false
}
variable "kms_key_id" {
  type    = string
  default = null
}
variable "labels" {
  type    = map(string)
  default = {}
}

provider "google" {
  project = var.project_id
}
provider "google-beta" {
  project = var.project_id
}

# You reach the cluster through its DNS endpoint, which IAM gates, so Cloud
# Shell's address needs no authorized network. A fresh token for each run.
data "google_client_config" "this" {}
data "google_container_cluster" "this" {
  name     = var.cluster_name
  location = var.cluster_location

  lifecycle {
    postcondition {
      condition     = try(self.control_plane_endpoints_config[0].dns_endpoint_config[0].allow_external_traffic, false)
      error_message = "Turn on the cluster's DNS endpoint first: gcloud container clusters update ${var.cluster_name} --location ${var.cluster_location} --enable-dns-access"
    }
  }
}
provider "kubernetes" {
  host  = "https://${data.google_container_cluster.this.control_plane_endpoints_config[0].dns_endpoint_config[0].endpoint}"
  token = data.google_client_config.this.access_token
}

module "dosu" {
  source = "../../modules/dosu-gke-customer"

  name = var.name

  project_id           = var.project_id
  region               = var.region
  dosu_service_account = var.dosu_service_account
  dosu_access          = var.dosu_access

  support_window_expires      = var.support_window_expires
  support_window_log_location = var.support_window_log_location

  cluster_name         = var.cluster_name
  cluster_location     = var.cluster_location
  node_service_account = var.node_service_account

  binauthz_policy    = var.binauthz_policy
  binauthz_attestors = var.binauthz_attestors
  image_repository   = var.image_repository
  admission_mode     = var.admission_mode

  namespace                 = var.namespace
  binauthz_enforcement_mode = var.binauthz_enforcement_mode
  shared_vpc_subnets        = var.shared_vpc_subnets
  create_kms_key            = var.create_kms_key
  kms_key_id                = var.kms_key_id
  labels                    = var.labels
}

output "bootstrap" {
  value = module.dosu.bootstrap
}

# The module was named adx before the rename to Dosu.
moved {
  from = module.adx
  to   = module.dosu
}
