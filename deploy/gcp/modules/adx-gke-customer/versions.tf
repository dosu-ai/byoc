terraform {
  # As the modules it wraps: 1.8 is the first with mock providers for
  # `tofu test`.
  required_version = ">= 1.8"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.0"
    }
    google-beta = {
      source  = "hashicorp/google-beta"
      version = ">= 6.0"
    }
    # Configured by the caller with cluster-admin on the cluster (README).
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.36"
    }
  }
}
