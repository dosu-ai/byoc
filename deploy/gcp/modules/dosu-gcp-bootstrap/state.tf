# The bucket for the OpenTofu state of the installation's platform and app stacks, which
# Dosu applies as dosu-manager. The bootstrap's own state is the customer's to
# keep, wherever they keep state.

resource "google_storage_bucket" "state" {
  project  = var.project_id
  name     = local.state_bucket_name
  location = var.region
  labels   = local.labels

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false

  versioning {
    enabled = true
  }

  # Keep the last 20 versions of each state file.
  lifecycle_rule {
    condition {
      num_newer_versions = 20
      with_state         = "ARCHIVED"
    }
    action {
      type = "Delete"
    }
  }

  dynamic "encryption" {
    for_each = local.use_kms ? [1] : []
    content {
      default_kms_key_name = local.kms_key_id
    }
  }

  depends_on = [
    google_project_service.this,
    google_kms_crypto_key_iam_member.service_agents,
  ]
}

# Read and write state and its lock files, in this bucket only.
resource "google_storage_bucket_iam_member" "manager_state" {
  bucket = google_storage_bucket.state.name
  role   = "roles/storage.objectUser"
  member = google_service_account.manager.member
}
