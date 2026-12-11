# The customer's side of ADX on Cloud Run, applied from Cloud Shell with the
# customer's own credentials: adx-gcp-bootstrap, from this same checkout of
# the release, so the module is pinned by the tag Cloud Shell cloned.
# tutorial.md walks through it; terraform.tfvars.example says what to fill.

terraform {
  required_version = ">= 1.8"

  required_providers {
    google      = { source = "hashicorp/google", version = ">= 6.0" }
    google-beta = { source = "hashicorp/google-beta", version = ">= 6.0" }
  }

  # Your own state, in a bucket of yours (tutorial.md makes it):
  #   tofu init -backend-config="bucket=PROJECT_ID-adx-bootstrap-state"
  backend "gcs" {
    prefix = "adx-bootstrap"
  }
}

provider "google" {}
provider "google-beta" {}

variable "project_id" {
  description = "The project dedicated to ADX."
  type        = string
}

variable "region" {
  description = "The region ADX runs in."
  type        = string
}

variable "dosu_service_account" {
  description = "Dosu's control-plane service account, from Dosu's kickoff (H1)."
  type        = string
}

variable "binauthz_attestors" {
  description = "Dosu's Binary Authorization attestor, from H1."
  type        = list(string)
}

variable "invoker_access" {
  description = "The preflight's \"Invoker access\" (H2): check_off or all_users."
  type        = string
  default     = "check_off"
}

variable "create_kms_key" {
  description = "Make a customer managed key for ADX's data (H2's CMEK: create)."
  type        = bool
  default     = false
}

variable "kms_key_id" {
  description = "Or your own key, as projects/P/locations/L/keyRings/R/cryptoKeys/K."
  type        = string
  default     = null
}

variable "shared_vpc_subnets" {
  description = "A Shared VPC subnet ADX runs in, if any (H2's network)."
  type        = list(object({ project = string, region = string, name = string }))
  default     = []
}

variable "require_binauthz_on_cloud_run" {
  description = "False only if a parent folder or the organization already makes Cloud Run check Binary Authorization (the preflight says)."
  type        = bool
  default     = true
}

variable "support_window_log_location" {
  type    = string
  default = "global"
}
variable "support_window_expires" {
  description = "Open a support window until this time (RFC 3339, at most 7 days ahead): Dosu may read ADX's services' and jobs' logs until then. Null keeps it closed."
  type        = string
  default     = null
}

variable "dosu_access" {
  description = "False, and apply, to revoke Dosu's access. ADX keeps running."
  type        = bool
  default     = true
}

module "adx" {
  source = "../../modules/adx-gcp-bootstrap"

  project_id                    = var.project_id
  region                        = var.region
  dosu_service_account          = var.dosu_service_account
  binauthz_attestors            = var.binauthz_attestors
  invoker_access                = var.invoker_access
  create_kms_key                = var.create_kms_key
  kms_key_id                    = var.kms_key_id
  shared_vpc_subnets            = var.shared_vpc_subnets
  require_binauthz_on_cloud_run = var.require_binauthz_on_cloud_run
  dosu_access                   = var.dosu_access
  support_window_expires        = var.support_window_expires
  support_window_log_location   = var.support_window_log_location
}

output "bootstrap" {
  description = "What Dosu needs (H5): names and emails, no secret values."
  value       = module.adx
}
