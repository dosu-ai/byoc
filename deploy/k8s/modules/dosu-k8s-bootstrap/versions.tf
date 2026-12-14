terraform {
  # As the AWS and GCP modules: 1.8 is the first with mock providers for
  # `tofu test`.
  required_version = ">= 1.8"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.36"
    }
  }
}
