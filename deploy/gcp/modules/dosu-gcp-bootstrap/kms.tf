# CMEK. The services that encrypt the installation's data act through their service
# agents, which need the key. The key is yours (kms_key_id) or one the
# bootstrap creates (create_kms_key); either way the bootstrap grants it, so
# dosu-manager holds no Cloud KMS permission at all. A key's IAM policy can
# grant decrypting or destroying it, so whoever may change it holds the data.

locals {
  use_kms    = var.create_kms_key || var.kms_key_id != null
  kms_key_id = var.create_kms_key ? google_kms_crypto_key.this[0].id : var.kms_key_id

  identity_services = [
    "artifactregistry.googleapis.com",
    "secretmanager.googleapis.com",
    "sqladmin.googleapis.com",
  ]

  service_agents = merge(
    { "storage.googleapis.com" = data.google_storage_project_service_account.this.member },
    { for service, identity in google_project_service_identity.this : service => identity.member },
  )
}

data "google_storage_project_service_account" "this" {
  project = var.project_id

  depends_on = [google_project_service.this]
}

resource "google_project_service_identity" "this" {
  provider = google-beta
  for_each = local.use_kms ? toset(local.identity_services) : toset([])

  project = var.project_id
  service = each.value

  depends_on = [google_project_service.this]
}

resource "google_kms_key_ring" "this" {
  count = var.create_kms_key ? 1 : 0

  project  = var.project_id
  name     = var.name
  location = var.region

  lifecycle {
    precondition {
      condition     = var.kms_key_id == null
      error_message = "Set kms_key_id or create_kms_key, not both."
    }
  }

  depends_on = [google_project_service.this]
}

# Destroying the bootstrap schedules this key's versions for destruction,
# and with them everything they encrypt: tear down Dosu first.
resource "google_kms_crypto_key" "this" {
  count = var.create_kms_key ? 1 : 0

  name            = "${var.name}-cmek"
  key_ring        = google_kms_key_ring.this[0].id
  purpose         = "ENCRYPT_DECRYPT"
  rotation_period = "7776000s" # 90 days
  labels          = local.labels
}

resource "google_kms_crypto_key_iam_member" "service_agents" {
  for_each = local.use_kms ? toset(concat(["storage.googleapis.com"], local.identity_services)) : toset([])

  crypto_key_id = local.kms_key_id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = local.service_agents[each.key]
}
