terraform {
  # As the modules it wraps: 1.8 is the first with mock providers for
  # `tofu test`.
  required_version = ">= 1.8"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0"
    }
    # Configured by the caller with cluster-admin on the cluster (README).
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.36"
    }
  }
}
