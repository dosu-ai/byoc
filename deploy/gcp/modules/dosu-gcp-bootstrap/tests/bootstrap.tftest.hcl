# Runs the bootstrap against mocked providers: no GCP project or credentials,
# and nothing is created. Runs apply rather than plan because Terraform leaves
# mocked computed values unknown during a plan.
#   tofu test        (or terraform test)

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
  # A cluster with Workload Identity (the project's pool) and the Gateway API.
  mock_data "google_container_cluster" {
    defaults = {
      workload_identity_config = [{ workload_pool = "adx-test.svc.id.goog" }]
      gateway_api_config       = [{ channel = "CHANNEL_STANDARD" }]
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

# Every run but names_everything_after_dosu checks an installation made
# before the rename (name = "adx"), whose names must not change.
variables {
  name                 = "adx"
  project_id           = "adx-test"
  region               = "us-central1"
  dosu_service_account = "adx-control@dosu-control.iam.gserviceaccount.com"
  binauthz_attestors   = ["projects/dosu-release/attestors/adx"]
}

run "manager_role_withholds_data_access" {
  command = apply

  assert {
    condition     = length(local.withheld_in_role) == 0
    error_message = "adxManager holds withheld permissions: ${join(", ", local.withheld_in_role)}"
  }

  # The task's explicit exclusions, checked by name as well as through the
  # guardrail list, so loosening guardrails.tf alone cannot pass this test.
  assert {
    condition = length(setintersection(google_project_iam_custom_role.manager.permissions, [
      "storage.objects.get",
      "storage.objects.list",
      "cloudsql.instances.connect",
      "cloudsql.instances.login",
      "cloudsql.instances.export",
      "cloudsql.instances.import",
      "secretmanager.versions.access",
      "secretmanager.versions.add",
      "resourcemanager.projects.setIamPolicy",
      "iam.serviceAccountKeys.create",
      "binaryauthorization.policy.update",
      "serviceusage.services.enable",
    ])) == 0
    error_message = "adxManager holds a permission the bootstrap promises to withhold."
  }

  assert {
    condition     = length([for p in google_project_iam_custom_role.manager.permissions : p if startswith(p, "iam.roles.") || startswith(p, "storage.objects.")]) == 0
    error_message = "adxManager holds iam.roles.* or storage.objects.* permissions."
  }

  assert {
    condition     = toset([for p in google_project_iam_custom_role.manager.permissions : p if endswith(p, ".setIamPolicy")]) == toset(["run.services.setIamPolicy"])
    error_message = "adxManager may change IAM policies beyond Cloud Run invokers."
  }

  assert {
    condition     = length([for p in google_project_iam_custom_role.manager.permissions : p if startswith(p, "cloudkms.")]) == 0
    error_message = "adxManager must hold no Cloud KMS permission."
  }

  # Spot checks that what Dosu needs is there.
  assert {
    condition = length(setsubtract([
      "run.services.update",
      "run.workerpools.update",
      "run.jobs.run",
      "cloudsql.instances.create",
      "storage.buckets.create",
      "secretmanager.secrets.create",
      "compute.urlMaps.update",
      "compute.routers.update",
      "certificatemanager.certs.create",
      "dns.resourceRecordSets.create",
      "artifactregistry.repositories.create",
      "monitoring.alertPolicies.create",
    ], google_project_iam_custom_role.manager.permissions)) == 0
    error_message = "adxManager is missing a permission Dosu needs."
  }
}

run "dosu_gets_one_binding" {
  command = apply

  assert {
    condition     = length(google_service_account_iam_member.dosu_token_creator) == 1
    error_message = "Expected exactly one binding for Dosu."
  }

  assert {
    condition     = google_service_account_iam_member.dosu_token_creator[0].role == "roles/iam.serviceAccountTokenCreator"
    error_message = "Dosu's binding must be Token Creator."
  }

  assert {
    condition     = google_service_account_iam_member.dosu_token_creator[0].member == "serviceAccount:adx-control@dosu-control.iam.gserviceaccount.com"
    error_message = "Dosu's binding is for the wrong account."
  }

  assert {
    condition     = google_service_account_iam_member.dosu_token_creator[0].service_account_id == google_service_account.manager.name
    error_message = "Dosu's binding must be on adx-manager."
  }

  # The manager gets its custom role on the project, actAs on the six
  # runtime accounts, and the state bucket: nothing else.
  assert {
    condition     = google_project_iam_member.manager.role == google_project_iam_custom_role.manager.name
    error_message = "adx-manager's project role must be adxManager."
  }

  assert {
    condition     = toset(keys(google_service_account_iam_member.manager_act_as)) == toset(["api", "worker", "seshi", "seshi_worker", "auth", "dashboard", "migrate"])
    error_message = "adx-manager must act as exactly the seven workload accounts (not seshi_sql)."
  }

  assert {
    condition     = alltrue([for b in google_service_account_iam_member.manager_act_as : b.role == "roles/iam.serviceAccountUser"])
    error_message = "adx-manager's runtime account grants must be Service Account User."
  }
}

# adx-manager may add versions to the license key, and to no other secret:
# a predefined role, not adxManager (which still withholds versions.add),
# under a condition naming that secret exactly.
run "manager_writes_the_license_key_only" {
  command = apply

  assert {
    condition     = google_project_iam_member.manager_license_writer.role == "roles/secretmanager.secretVersionAdder" && google_project_iam_member.manager_license_writer.member == google_service_account.manager.member
    error_message = "adx-manager must be able to add versions to the license key."
  }
  assert {
    condition     = google_project_iam_member.manager_license_writer.condition[0].expression == "resource.name == \"projects/123456789012/secrets/adx-license-key\" || resource.name.startsWith(\"projects/123456789012/secrets/adx-license-key/\")"
    error_message = "The license writer grant must name adx-license-key exactly, not a prefix."
  }
  assert {
    condition     = output.manager_writable_secrets == ["projects/123456789012/secrets/adx-license-key"]
    error_message = "The output must name the license key as the one secret adx-manager writes."
  }
  assert {
    condition     = !contains(google_project_iam_custom_role.manager.permissions, "secretmanager.versions.add") && !contains(google_project_iam_custom_role.manager.permissions, "secretmanager.versions.access")
    error_message = "adxManager itself must still add and read no secret version."
  }
}

run "revoke_dosu_access" {
  command = apply

  variables {
    dosu_access = false
  }

  assert {
    condition     = length(google_service_account_iam_member.dosu_token_creator) == 0
    error_message = "dosu_access = false must remove Dosu's binding."
  }

  assert {
    condition     = google_project_iam_custom_role.manager.role_id == "adxManager"
    error_message = "Revoking access should leave the role in place."
  }
}

run "clock" {
  command = apply

  module {
    source = "./tests/clock"
  }
}

run "support_window_closed_by_default" {
  command = apply

  assert {
    condition     = length(google_project_iam_member.manager_support_logs) == 0 && length(google_logging_log_view.support) == 0 && output.support_window == null
    error_message = "With no support_window_expires, adx-manager must get no log access, and no view is made."
  }
}

run "support_window_open" {
  command = apply

  variables {
    support_window_expires = run.clock.in_72h
  }

  assert {
    condition     = google_project_iam_member.manager_support_logs[0].role == "roles/logging.viewAccessor" && google_project_iam_member.manager_support_logs[0].member == google_service_account.manager.member
    error_message = "An open support window must let adx-manager read a log view, not the project's logs."
  }
  assert {
    condition     = google_project_iam_member.manager_support_logs[0].condition[0].expression == "resource.name == \"projects/adx-test/locations/global/buckets/_Default/views/adx-support\" && request.time < timestamp(\"${var.support_window_expires}\")"
    error_message = "The support window's grant must name the installation's log view and expire at support_window_expires."
  }
  assert {
    condition     = google_project_iam_member.manager_support_logs[0].condition[0].title == "ADX support window" && google_project_iam_member.manager_support_logs[0].condition[0].description == "Dosu may read ADX's workloads' logs (log view adx-support) until ${var.support_window_expires}. Opened by you in adx-gcp-bootstrap (support_window_expires)."
    error_message = "An install named adx keeps the support window condition's text, which a change would replace."
  }
  assert {
    condition     = google_logging_log_view.support[0].bucket == "projects/adx-test/locations/global/buckets/_Default" && google_logging_log_view.support[0].filter == "resource.type=\"cloud_run_revision\" OR resource.type=\"cloud_run_job\" OR resource.type=\"cloud_run_worker_pool\""
    error_message = "On Cloud Run the view must hold the installation's services', jobs' and worker pools' entries only."
  }
  assert {
    condition     = output.support_window.expires == var.support_window_expires && output.support_window.view == "projects/adx-test/locations/global/buckets/_Default/views/adx-support"
    error_message = "The output must say until when the window is open, and through which view."
  }
  assert {
    condition     = length(local.withheld_in_role) == 0
    error_message = "The support window must not add log access to adxManager itself."
  }
}

run "support_window_open_on_gke" {
  command = apply

  variables {
    runtime = "gke"
    gke = {
      cluster_name     = "prod"
      cluster_location = "us-central1"
    }
    support_window_expires      = run.clock.in_24h
    support_window_log_location = "europe-west1"
  }

  assert {
    condition     = google_logging_log_view.support[0].bucket == "projects/adx-test/locations/europe-west1/buckets/_Default"
    error_message = "The view must go in the _Default bucket where support_window_log_location says it is."
  }
  assert {
    condition     = google_logging_log_view.support[0].filter == "resource.type=\"k8s_container\" AND resource.labels.cluster_name=\"prod\" AND resource.labels.namespace_name=\"adx\""
    error_message = "On GKE the view must hold the adx namespace's containers' entries only."
  }
}

run "support_window_past_is_closed" {
  command = apply

  variables {
    support_window_expires = "2020-01-01T00:00:00Z"
  }

  assert {
    condition     = length(google_project_iam_member.manager_support_logs) == 0 && output.support_window == null
    error_message = "A support window whose time has passed must grant nothing."
  }
}

run "support_window_needs_dosu_access" {
  command = apply

  variables {
    dosu_access            = false
    support_window_expires = run.clock.in_24h
  }

  assert {
    condition     = length(google_project_iam_member.manager_support_logs) == 0
    error_message = "With dosu_access = false, the support window must grant nothing."
  }
}

run "support_window_at_most_a_week" {
  command = plan

  variables {
    support_window_expires = run.clock.in_200h
  }

  expect_failures = [google_project_iam_member.manager_support_logs]
}

run "support_window_rejects_a_bad_time" {
  command = plan

  variables {
    support_window_expires = "next friday"
  }

  expect_failures = [var.support_window_expires]
}

run "names_everything_after_dosu" {
  command = apply

  variables {
    name = "dosu"
  }

  assert {
    condition     = google_service_account.manager.account_id == "dosu-manager" && google_project_iam_custom_role.manager.role_id == "dosuManager" && google_project_iam_custom_role.database_init.role_id == "dosuDatabaseInit"
    error_message = "The manager and its roles are named after dosu."
  }
  assert {
    condition     = google_service_account.runtime["seshi_worker"].account_id == "dosu-seshi-worker" && output.name == "dosu"
    error_message = "The runtime accounts are named dosu-*."
  }
  assert {
    condition     = output.state_bucket == "adx-test-dosu-tofu-state" && output.session_bucket == "adx-test-dosu-sessions" && output.search_bucket == "adx-test-dosu-search"
    error_message = "The buckets' default names have dosu in them."
  }
  assert {
    condition     = output.manager_writable_secrets == ["projects/123456789012/secrets/dosu-license-key"] && strcontains(google_project_iam_member.runtime["api roles/secretmanager.secretAccessor"].condition[0].expression, "/secrets/dosu-")
    error_message = "Secret grants are on the dosu- prefix."
  }
}

run "runtime_accounts_are_scoped" {
  command = apply

  assert {
    condition     = toset(keys(google_service_account.runtime)) == toset(["api", "worker", "seshi", "seshi_worker", "seshi_sql", "auth", "dashboard", "migrate"])
    error_message = "Expected the eight runtime/delegated accounts."
  }

  assert {
    condition     = google_service_account.runtime["seshi_worker"].account_id == "adx-seshi-worker" && google_service_account.runtime["seshi_sql"].account_id == "adx-seshi-sql"
    error_message = "Service account IDs must use hyphens, not underscores."
  }

  assert {
    condition     = output.search_bucket == "adx-test-adx-search"
    error_message = "Expected default search bucket name."
  }

  # Only seshi and seshi_worker touch the session bucket; only seshi_worker
  # writes the search bucket; seshi and seshi_sql read the search bucket only.
  assert {
    condition = toset([
      for k, b in google_project_iam_member.runtime : k if b.role == "roles/storage.objectUser"
      ]) == toset([
      "seshi sessions roles/storage.objectUser",
      "seshi_worker sessions roles/storage.objectUser",
      "seshi_worker search roles/storage.objectUser",
    ])
    error_message = "Only seshi (sessions) and seshi_worker (sessions + search) should get objectUser."
  }

  assert {
    condition = toset([
      for k, b in google_project_iam_member.runtime : k if b.role == "roles/storage.objectViewer"
      ]) == toset([
      "seshi search roles/storage.objectViewer",
      "seshi_sql search roles/storage.objectViewer",
    ])
    error_message = "Only seshi and seshi_sql should get objectViewer on the search bucket."
  }

  assert {
    condition     = strcontains(google_project_iam_member.runtime["seshi sessions roles/storage.objectUser"].condition[0].expression, "projects/_/buckets/adx-test-adx-sessions/objects/") && strcontains(google_project_iam_member.runtime["seshi_sql search roles/storage.objectViewer"].condition[0].expression, "projects/_/buckets/adx-test-adx-search/objects/")
    error_message = "Bucket access must be conditioned on the respective session or search bucket."
  }

  # adx-seshi-sql has zero secret access and zero session-bucket access, and
  # only adx-seshi may impersonate it.
  assert {
    condition     = toset([for k, b in google_project_iam_member.runtime : k if startswith(k, "seshi_sql ")]) == toset(["seshi_sql search roles/storage.objectViewer"])
    error_message = "seshi_sql must hold only objectViewer on the search bucket."
  }
  assert {
    condition     = google_service_account_iam_member.seshi_sql_token_creator.role == "roles/iam.serviceAccountTokenCreator" && google_service_account_iam_member.seshi_sql_token_creator.service_account_id == google_service_account.runtime["seshi_sql"].name && google_service_account_iam_member.seshi_sql_token_creator.member == google_service_account.runtime["seshi"].member
    error_message = "Only adx-seshi may mint short-lived tokens for adx-seshi-sql."
  }

  # Every secret grant is conditioned on the Dosu prefix.
  assert {
    condition = alltrue([
      for b in google_project_iam_member.runtime : strcontains(b.condition[0].expression, "projects/123456789012/secrets/adx-")
      if startswith(b.role, "roles/secretmanager.")
    ])
    error_message = "Secret grants must be conditioned on the adx- prefix."
  }

  # Only the first-run job (migrate) and seshi's token job write secrets,
  # seshi only its own.
  assert {
    condition     = toset([for k, b in google_project_iam_member.runtime : k if b.role == "roles/secretmanager.secretVersionAdder"]) == toset(["migrate roles/secretmanager.secretVersionAdder", "seshi roles/secretmanager.secretVersionAdder"])
    error_message = "Only migrate and seshi should add secret versions."
  }
  assert {
    condition     = strcontains(google_project_iam_member.runtime["seshi roles/secretmanager.secretVersionAdder"].condition[0].expression, "/secrets/adx-seshi-\")")
    error_message = "seshi may write only its own adx-seshi- secrets."
  }
  assert {
    condition     = toset(google_project_iam_custom_role.database_init.permissions) == toset(["cloudsql.instances.get", "cloudsql.users.update"])
    error_message = "The first-run job's database role must stay this narrow."
  }

  # Reads: the API, worker and first-run job every Dosu secret; the others
  # only what they mount.
  assert {
    condition = alltrue([
      for name in ["api", "worker", "migrate"] :
      google_project_iam_member.runtime["${name} roles/secretmanager.secretAccessor"].condition[0].expression == "resource.name.startsWith(\"projects/123456789012/secrets/adx-\")"
    ])
    error_message = "The API, worker and migrate read every Dosu secret."
  }
  assert {
    condition     = google_project_iam_member.runtime["dashboard roles/secretmanager.secretAccessor"].condition[0].expression == "resource.name.startsWith(\"projects/123456789012/secrets/adx-supabase-publishable-key/\")"
    error_message = "The dashboard reads the publishable key only."
  }
  assert {
    condition     = google_project_iam_member.runtime["auth roles/secretmanager.secretAccessor"].condition[0].expression == "resource.name.startsWith(\"projects/123456789012/secrets/adx-supabase-auth-admin-password/\") || resource.name.startsWith(\"projects/123456789012/secrets/adx-jwt-secret/\") || resource.name.startsWith(\"projects/123456789012/secrets/adx-gotrue-jwt-keys/\") || resource.name.startsWith(\"projects/123456789012/secrets/adx-gotrue-saml-private-key/\") || resource.name.startsWith(\"projects/123456789012/secrets/adx-google-client-secret/\")"
    error_message = "GoTrue reads its database password, its JWT keys, its SAML key and the Google client's secret only."
  }
  assert {
    condition     = length(regexall("adx-seshi-", google_project_iam_member.runtime["seshi roles/secretmanager.secretAccessor"].condition[0].expression)) == 3 && strcontains(google_project_iam_member.runtime["seshi roles/secretmanager.secretAccessor"].condition[0].expression, "/secrets/adx-sealing-key/") && !strcontains(google_project_iam_member.runtime["seshi roles/secretmanager.secretAccessor"].condition[0].expression, "postgres")
    error_message = "seshi reads its three tokens and its sealing key only."
  }
  assert {
    condition     = google_project_iam_member.runtime["seshi_worker roles/secretmanager.secretAccessor"].condition[0].expression == "resource.name.startsWith(\"projects/123456789012/secrets/adx-sealing-key/\")"
    error_message = "seshi_worker reads its sealing key only."
  }
}

run "state_bucket" {
  command = apply

  assert {
    condition     = google_storage_bucket.state.name == "adx-test-adx-tofu-state"
    error_message = "Unexpected state bucket name."
  }

  assert {
    condition     = google_storage_bucket.state.versioning[0].enabled && google_storage_bucket.state.uniform_bucket_level_access && google_storage_bucket.state.public_access_prevention == "enforced"
    error_message = "The state bucket must be versioned, uniform and never public."
  }

  assert {
    condition     = length(google_storage_bucket.state.encryption) == 0
    error_message = "No CMEK unless a key is given."
  }

  assert {
    condition     = google_storage_bucket_iam_member.manager_state.role == "roles/storage.objectUser"
    error_message = "adx-manager needs object access to the state bucket."
  }
}

run "binary_authorization" {
  command = apply

  assert {
    condition     = google_binary_authorization_policy.this[0].default_admission_rule[0].evaluation_mode == "REQUIRE_ATTESTATION"
    error_message = "Images must need an attestation."
  }

  assert {
    condition     = toset(google_binary_authorization_policy.this[0].default_admission_rule[0].require_attestations_by) == toset(["projects/dosu-release/attestors/adx"])
    error_message = "The policy must require Dosu's attestor."
  }

  assert {
    condition     = google_org_policy_policy.run_invoker_check[0].spec[0].rules[0].enforce == "FALSE" && google_org_policy_policy.run_invoker_check[0].name == "projects/adx-test/policies/run.managed.requireInvokerIam"
    error_message = "The project must let Cloud Run services turn off the invoker check."
  }

  assert {
    condition     = google_org_policy_policy.run_binauthz[0].spec[0].rules[0].values[0].allowed_values == tolist(["default"])
    error_message = "Cloud Run must be required to apply the project's policy."
  }

  assert {
    condition     = contains(local.services, "binaryauthorization.googleapis.com") && contains(local.services, "run.googleapis.com")
    error_message = "The services Dosu needs must be enabled."
  }
}

run "shared_vpc" {
  command = apply

  variables {
    shared_vpc_subnets = [
      { project = "host-net", region = "us-central1", name = "adx" },
      { project = "host-net", region = "us-central1", name = "adx-proxy" },
    ]
  }

  assert {
    condition     = length(google_compute_subnetwork_iam_member.shared_vpc) == 4
    error_message = "Expected networkUser for adx-manager and the Cloud Run agent on each of the two subnets."
  }

  assert {
    condition     = alltrue([for b in google_compute_subnetwork_iam_member.shared_vpc : b.role == "roles/compute.networkUser" && b.project == "host-net"])
    error_message = "Shared VPC grants must be networkUser on the host project's subnets."
  }

  assert {
    condition     = google_compute_subnetwork_iam_member.shared_vpc["host-net/us-central1/adx cloud_run_agent"].member == "serviceAccount:service-123456789012@serverless-robot-prod.iam.gserviceaccount.com"
    error_message = "The Cloud Run service agent should get the subnet."
  }
}

run "no_shared_vpc_by_default" {
  command = apply

  assert {
    condition     = length(google_compute_subnetwork_iam_member.shared_vpc) == 0
    error_message = "No Shared VPC grants without subnets."
  }
}

run "cmek" {
  command = apply

  variables {
    kms_key_id = "projects/kms-proj/locations/us-central1/keyRings/adx/cryptoKeys/adx"
  }

  assert {
    condition     = google_storage_bucket.state.encryption[0].default_kms_key_name == "projects/kms-proj/locations/us-central1/keyRings/adx/cryptoKeys/adx"
    error_message = "The state bucket must use the key."
  }

  assert {
    condition     = toset(keys(google_kms_crypto_key_iam_member.service_agents)) == toset(["storage.googleapis.com", "sqladmin.googleapis.com", "secretmanager.googleapis.com", "artifactregistry.googleapis.com"])
    error_message = "Each service that encrypts Dosu data needs the key."
  }

  assert {
    condition     = length(google_kms_crypto_key.this) == 0 && output.kms_key_id == "projects/kms-proj/locations/us-central1/keyRings/adx/cryptoKeys/adx"
    error_message = "A key you give is used, not a new one."
  }

  assert {
    condition     = alltrue([for b in google_kms_crypto_key_iam_member.service_agents : b.role == "roles/cloudkms.cryptoKeyEncrypterDecrypter"])
    error_message = "Service agents get encrypter/decrypter and nothing more."
  }
}

run "cmek_created" {
  command = apply

  variables {
    create_kms_key = true
  }

  assert {
    condition     = google_kms_key_ring.this[0].location == "us-central1" && google_kms_crypto_key.this[0].rotation_period == "7776000s"
    error_message = "The key is made in the region and rotated."
  }

  assert {
    condition     = output.kms_key_id == google_kms_crypto_key.this[0].id && google_storage_bucket.state.encryption[0].default_kms_key_name == google_kms_crypto_key.this[0].id
    error_message = "The created key is the one used and output."
  }

  assert {
    condition     = alltrue([for b in google_kms_crypto_key_iam_member.service_agents : b.crypto_key_id == google_kms_crypto_key.this[0].id]) && length(google_kms_crypto_key_iam_member.service_agents) == 4
    error_message = "The bootstrap grants the service agents on the key it made."
  }
}

run "no_cmek_by_default" {
  command = apply

  assert {
    condition     = length(google_kms_crypto_key_iam_member.service_agents) == 0 && length(google_project_service_identity.this) == 0 && output.kms_key_id == null
    error_message = "No key, no grants."
  }
}

run "invoker_all_users" {
  command = apply

  variables {
    invoker_access = "all_users"
  }

  assert {
    condition     = length(google_org_policy_policy.run_invoker_check) == 0 && output.invoker_access == "all_users"
    error_message = "With allUsers invoking, the project needs no requireInvokerIam exemption."
  }
}

run "rejects_two_keys" {
  command = plan

  variables {
    create_kms_key = true
    kms_key_id     = "projects/kms-proj/locations/us-central1/keyRings/adx/cryptoKeys/adx"
  }

  expect_failures = [google_kms_key_ring.this]
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    project_id           = "Not_A_Project"
    dosu_service_account = "someone@example.com"
    binauthz_attestors   = ["dosu-release/adx"]
    kms_key_id           = "not-a-key"
    runtime              = "ecs"
    invoker_access       = "open"
  }

  expect_failures = [
    var.project_id,
    var.dosu_service_account,
    var.binauthz_attestors,
    var.kms_key_id,
    var.runtime,
    var.invoker_access,
  ]
}

run "gke_accounts_and_workload_identity" {
  command = apply

  variables {
    runtime = "gke"
    gke = {
      cluster_name     = "prod"
      cluster_location = "us-central1"
    }
  }

  # Only the workloads that call Google's APIs, plus ESO's reader.
  assert {
    condition     = toset(keys(google_service_account.runtime)) == toset(["seshi", "seshi_worker", "seshi_sql", "migrate", "secrets"])
    error_message = "GKE accounts: ${join(", ", keys(google_service_account.runtime))}"
  }

  assert {
    condition = alltrue([
      for name, ksa in { seshi = "adx-seshi", seshi_worker = "adx-seshi-worker", migrate = "adx-migrate", secrets = "adx-secrets" } :
      google_service_account_iam_member.workload_identity[name].member == "serviceAccount:adx-test.svc.id.goog[adx/${ksa}]" &&
      google_service_account_iam_member.workload_identity[name].role == "roles/iam.workloadIdentityUser"
    ])
    error_message = "Each account must trust its own ServiceAccount in the cluster's pool, in the installation's namespace."
  }

  # adx-seshi-sql is never a pod's identity.
  assert {
    condition     = !contains(keys(google_service_account_iam_member.workload_identity), "seshi_sql")
    error_message = "adx-seshi-sql must not trust a ServiceAccount."
  }

  # The secrets reader reads the installation's secrets and writes none.
  assert {
    condition     = google_project_iam_member.runtime["secrets roles/secretmanager.secretAccessor"].condition[0].expression == "resource.name.startsWith(\"projects/123456789012/secrets/adx-\")" && !contains(keys(google_project_iam_member.runtime), "secrets roles/secretmanager.secretVersionAdder")
    error_message = "adx-secrets must read the installation's secrets only, and write none."
  }

  # No actAs on GKE: pods get their account from their ServiceAccount.
  assert {
    condition     = length(google_service_account_iam_member.manager_act_as) == 0
    error_message = "adx-manager needs no actAs on GKE."
  }

  assert {
    condition     = google_project_iam_member.manager_cluster_viewer[0].project == "adx-test" && google_project_iam_member.manager_cluster_viewer[0].role == "roles/container.clusterViewer"
    error_message = "adx-manager must be a cluster viewer in the cluster's project."
  }

  assert {
    condition     = !anytrue([for p in google_project_iam_custom_role.manager.permissions : startswith(p, "container.") || startswith(p, "run.")])
    error_message = "adxManager must hold no container.* or run.* permission on GKE."
  }

  assert {
    condition     = contains(local.services, "container.googleapis.com") && !contains(local.services, "run.googleapis.com")
    error_message = "GKE enables the Kubernetes Engine API, not Cloud Run's."
  }

  assert {
    condition     = length(google_org_policy_policy.run_binauthz) == 0 && length(google_org_policy_policy.run_invoker_check) == 0
    error_message = "Cloud Run's org policies don't apply on GKE."
  }

  assert {
    condition = output.gke.secret_store_provider.gcpsm.projectID == "adx-test" && output.gke.secret_store_provider.gcpsm.auth.workloadIdentity == {
      clusterLocation   = "us-central1"
      clusterName       = "prod"
      clusterProjectID  = "adx-test"
      serviceAccountRef = { name = "adx-secrets" }
    }
    error_message = "The SecretStore must read this project's secrets as adx-secrets."
  }

  assert {
    condition     = output.gke.service_account_annotations["seshi-worker"]["iam.gke.io/gcp-service-account"] == google_service_account.runtime["seshi_worker"].email && toset(keys(output.gke.service_account_annotations)) == toset(["seshi", "seshi-worker", "migrate", "secrets"])
    error_message = "Annotations go on adx-seshi, adx-seshi-worker, adx-migrate and adx-secrets."
  }

  assert {
    condition     = output.gke.manager_user == "adx-manager@adx-test.iam.gserviceaccount.com" && output.runtime == "gke"
    error_message = "dosu-k8s-bootstrap binds its Role to adx-manager's email."
  }
}

run "gke_in_this_project_pull_mode" {
  command = apply

  variables {
    runtime = "gke"
    gke = {
      cluster_name     = "adx"
      cluster_location = "us-central1-a"
      namespace        = "adx-prod"
      pull_mode        = true
    }
  }

  assert {
    condition     = google_service_account_iam_member.workload_identity["seshi"].member == "serviceAccount:adx-test.svc.id.goog[adx-prod/adx-seshi]"
    error_message = "The namespace is gke.namespace."
  }

  assert {
    condition     = length(google_project_iam_member.manager_cluster_viewer) == 0 && output.gke.manager_user == null
    error_message = "Pull mode gives adx-manager no way into the cluster."
  }
}

run "cloud_run_has_no_gke_pieces" {
  command = apply

  assert {
    condition     = !contains(keys(google_service_account.runtime), "secrets") && length(google_service_account_iam_member.workload_identity) == 0 && length(google_project_iam_member.manager_cluster_viewer) == 0 && output.gke == null
    error_message = "Cloud Run must not get GKE's accounts or bindings."
  }
}

run "rejects_gke_without_a_cluster" {
  command = plan

  variables {
    runtime = "gke"
  }

  expect_failures = [google_service_account.manager]
}

run "gke_without_the_projects_binauthz_policy" {
  command = apply

  variables {
    runtime            = "gke"
    gke                = { cluster_name = "prod", cluster_location = "us-central1", node_service_account = "nodes@adx-test.iam.gserviceaccount.com" }
    binauthz_policy    = false
    binauthz_attestors = []
  }

  assert {
    condition     = length(google_binary_authorization_policy.this) == 0 && !output.binauthz_policy
    error_message = "binauthz_policy = false must leave the project's Binary Authorization policy alone."
  }
  assert {
    condition     = google_project_iam_member.node_image_reader[0].role == "roles/artifactregistry.reader" && google_project_iam_member.node_image_reader[0].member == "serviceAccount:nodes@adx-test.iam.gserviceaccount.com"
    error_message = "The nodes' account must be able to pull the installation's image."
  }
  assert {
    condition     = length(google_project_iam_member.node_image_reader[0].condition) == 0
    error_message = "The grant must have no condition: Artifact Registry gives IAM Conditions no resource.name, so a condition on it never grants."
  }
}

run "no_node_reader_unless_asked" {
  command = apply

  variables {
    runtime = "gke"
    gke     = { cluster_name = "prod", cluster_location = "us-central1" }
  }

  assert {
    condition     = length(google_project_iam_member.node_image_reader) == 0 && length(google_binary_authorization_policy.this) == 1
    error_message = "Without node_service_account, no grant; by default, the policy."
  }
}

run "cloud_run_needs_the_binauthz_policy" {
  command = plan

  variables {
    binauthz_policy = false
  }

  expect_failures = [google_service_account.manager]
}

run "the_policy_needs_an_attestor" {
  command = plan

  variables {
    binauthz_attestors = []
  }

  expect_failures = [google_binary_authorization_policy.this]
}

run "rejects_a_cluster_without_workload_identity" {
  command = plan

  variables {
    runtime = "gke"
    gke     = { cluster_name = "prod", cluster_location = "us-central1" }
  }

  override_data {
    target = data.google_container_cluster.this
    values = {
      workload_identity_config = []
      gateway_api_config       = [{ channel = "CHANNEL_STANDARD" }]
    }
  }

  expect_failures = [data.google_container_cluster.this]
}

run "rejects_a_cluster_without_the_gateway_api" {
  command = plan

  variables {
    runtime = "gke"
    gke     = { cluster_name = "prod", cluster_location = "us-central1" }
  }

  override_data {
    target = data.google_container_cluster.this
    values = {
      workload_identity_config = [{ workload_pool = "adx-test.svc.id.goog" }]
      gateway_api_config       = [{ channel = "CHANNEL_DISABLED" }]
    }
  }

  expect_failures = [data.google_container_cluster.this]
}

run "vertex_ai_access" {
  command = apply

  variables {
    vertex_ai_access = true
  }

  # The API and the worker call Vertex AI's models, and the API is on.
  assert {
    condition     = google_project_iam_member.runtime["api roles/aiplatform.user"].member == google_service_account.runtime["api"].member && google_project_iam_member.runtime["worker roles/aiplatform.user"].member == google_service_account.runtime["worker"].member
    error_message = "With vertex_ai_access the API and the worker get roles/aiplatform.user."
  }
  assert {
    condition     = length([for k in keys(google_project_iam_member.runtime) : k if endswith(k, "roles/aiplatform.user")]) == 2
    error_message = "Only the API and the worker get roles/aiplatform.user."
  }
  assert {
    condition     = contains(keys(google_project_service.this), "aiplatform.googleapis.com")
    error_message = "vertex_ai_access turns the Vertex AI API on."
  }
}

run "gke_vertex_ai_access" {
  command = apply

  variables {
    runtime          = "gke"
    vertex_ai_access = true
    gke = {
      cluster_name     = "prod"
      cluster_location = "us-central1"
    }
  }

  # On GKE the API and the worker get accounts for Vertex AI alone, through
  # Workload Identity, and read no secrets from Secret Manager.
  assert {
    condition     = google_service_account_iam_member.workload_identity["api"].member == "serviceAccount:adx-test.svc.id.goog[adx/adx-api]" && contains(keys(google_service_account_iam_member.workload_identity), "worker")
    error_message = "adx-api and adx-worker reach their accounts through Workload Identity."
  }
  assert {
    condition     = toset([for k, b in google_project_iam_member.runtime : b.role if startswith(k, "api ") && !contains(local.observability_roles, b.role)]) == toset(["roles/aiplatform.user"]) && !contains(keys(google_project_iam_member.runtime), "api roles/secretmanager.secretAccessor")
    error_message = "On GKE the API's account holds Vertex AI's role only."
  }
  assert {
    condition     = output.gke.service_account_annotations["api"]["iam.gke.io/gcp-service-account"] == google_service_account.runtime["api"].email
    error_message = "dosu-k8s-bootstrap annotates adx-api with its account."
  }
}
