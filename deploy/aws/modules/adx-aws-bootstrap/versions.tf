terraform {
  # OpenTofu 1.8 and Terraform 1.7 are the first with mock providers for
  # `tofu test`; 1.8 is the floor for both, as for the GCP modules.
  required_version = ">= 1.8"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0"
    }
  }
}
