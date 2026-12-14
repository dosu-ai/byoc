# Applies the Cloud Shell configuration against mocked providers, with the
# example settings: what the tutorial has the customer apply, and what Dosu
# reads from its output (H5).
#   tofu init -backend=false && tofu test

mock_provider "google" {
  mock_data "google_project" {
    defaults = {
      number = "123456789012"
    }
  }
  mock_data "google_storage_project_service_account" {
    defaults = {
      email_address = "service-123456789012@gs-project-accounts.iam.gserviceaccount.com"
      member        = "serviceAccount:service-123456789012@gs-project-accounts.iam.gserviceaccount.com"
    }
  }
  mock_resource "google_service_account" {
    defaults = {
      name   = "projects/adx-test/serviceAccounts/adx-mock@adx-test.iam.gserviceaccount.com"
      email  = "adx-mock@adx-test.iam.gserviceaccount.com"
      member = "serviceAccount:adx-mock@adx-test.iam.gserviceaccount.com"
    }
  }
  mock_resource "google_project_iam_custom_role" {
    defaults = {
      name = "projects/adx-test/roles/adxManager"
    }
  }
}

mock_provider "google-beta" {
  mock_resource "google_project_service_identity" {
    defaults = {
      email  = "service-123456789012@gcp-sa-mock.iam.gserviceaccount.com"
      member = "serviceAccount:service-123456789012@gcp-sa-mock.iam.gserviceaccount.com"
    }
  }
}
variables {
  project_id           = "acme-adx"
  region               = "us-central1"
  dosu_service_account = "adx-control@dosu-control.iam.gserviceaccount.com"
  binauthz_attestors   = ["projects/dosu-release/attestors/adx"]
}

run "cloud_run_bootstrap" {
  command = apply

  assert {
    condition     = output.bootstrap.runtime == "cloudrun" && output.bootstrap.invoker_access == "check_off"
    error_message = "The Cloud Shell configuration bootstraps Cloud Run, with the default invoker access."
  }
  assert {
    condition     = output.bootstrap.state_bucket == "acme-adx-dosu-tofu-state" && output.bootstrap.manager_writable_secrets == ["projects/123456789012/secrets/dosu-license-key"]
    error_message = "H5 carries the state bucket, and the license key is the one secret dosu-manager may write."
  }
  assert {
    condition     = length(module.dosu.runtime_service_accounts) == 8
    error_message = "Every Cloud Run workload gets its account."
  }
}
