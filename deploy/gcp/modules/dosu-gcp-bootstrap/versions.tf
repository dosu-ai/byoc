terraform {
  # OpenTofu 1.8 and Terraform 1.7 are the first with mock providers for
  # `tofu test`; 1.8 is the floor for both.
  required_version = ">= 1.8"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.0"
    }
    # Service agent identities, for CMEK.
    google-beta = {
      source  = "hashicorp/google-beta"
      version = ">= 6.0"
    }
  }
}
