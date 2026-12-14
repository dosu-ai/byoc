# Both bootstraps against mocked providers: no project, no cluster, nothing
# created. Each module's own tests check what it makes; these check that one
# apply wires the first's gke output into the second.
#   tofu test        (or terraform test)

mock_provider "google" {
  mock_data "google_project" {
    defaults = {
      number = "123456789012"
    }
  }
  mock_data "google_container_cluster" {
    defaults = {
      workload_identity_config = [{ workload_pool = "acme-adx.svc.id.goog" }]
      gateway_api_config       = [{ channel = "CHANNEL_STANDARD" }]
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
      name   = "projects/acme-adx/serviceAccounts/adx-mock@acme-adx.iam.gserviceaccount.com"
      email  = "adx-mock@acme-adx.iam.gserviceaccount.com"
      member = "serviceAccount:adx-mock@acme-adx.iam.gserviceaccount.com"
    }
  }
  mock_resource "google_project_iam_custom_role" {
    defaults = {
      name = "projects/acme-adx/roles/adxManager"
    }
  }
}

mock_provider "google-beta" {}

mock_provider "kubernetes" {}

override_resource {
  target = module.k8s.kubernetes_manifest.workload_policy
  values = { object = {} }
}
override_resource {
  target = module.k8s.kubernetes_manifest.workload_binding
  values = { object = {} }
}
override_resource {
  target = module.k8s.kubernetes_manifest.secret_policy
  values = { object = {} }
}
override_resource {
  target = module.k8s.kubernetes_manifest.secret_binding
  values = { object = {} }
}
override_resource {
  target = module.k8s.kubernetes_manifest.secret_store
  values = { object = {} }
}
override_resource {
  target = module.k8s.kubernetes_manifest.external_secret_policy
  values = { object = {} }
}
override_resource {
  target = module.k8s.kubernetes_manifest.external_secret_binding
  values = { object = {} }
}

variables {
  project_id           = "acme-adx"
  region               = "us-central1"
  dosu_service_account = "adx-control@dosu-control.iam.gserviceaccount.com"
  binauthz_attestors   = ["projects/dosu-release/attestors/adx"]
  cluster_name         = "prod"
  cluster_location     = "us-central1"
}

run "one_apply_makes_both" {
  command = apply

  assert {
    condition     = output.bootstrap.runtime == "gke" && output.bootstrap.gke.cluster_name == "prod" && !output.bootstrap.gke.pull_mode && output.bootstrap.binauthz_policy
    error_message = "The GCP side must be the GKE runtime, for the named cluster, with the Binary Authorization policy by default."
  }
  assert {
    condition     = module.k8s.namespace == output.bootstrap.gke.namespace && module.k8s.secrets.mode == "external-secrets" && module.k8s.admission_mode == "warn"
    error_message = "The cluster side must use the GCP side's namespace and External Secrets, and start by warning."
  }
  assert {
    condition     = output.image_repository == "us-central1-docker.pkg.dev/acme-adx/dosu-images/dosu-ai/dosu-adx"
    error_message = "By default the installation's pods run images from the base module's repository only."
  }
  assert {
    condition     = output.bootstrap.manager_writable_secrets == ["projects/123456789012/secrets/dosu-license-key"]
    error_message = "Dosu must be able to write the license key, and only it."
  }
}

run "own_policy_mirror_and_deny" {
  command = apply

  variables {
    binauthz_policy      = false
    binauthz_attestors   = []
    image_repository     = "us-docker.pkg.dev/acme-mirror/images/dosu-adx"
    admission_mode       = "deny"
    node_service_account = "nodes@acme-adx.iam.gserviceaccount.com"
    dosu_access          = false
  }

  assert {
    condition     = !output.bootstrap.binauthz_policy && output.image_repository == "us-docker.pkg.dev/acme-mirror/images/dosu-adx" && module.k8s.admission_mode == "deny"
    error_message = "The policy opt-out, a mirror and admission_mode must reach their modules."
  }
}

# A first apply plans the cluster side before the accounts exist, so their
# emails are unknown then (as computed values are in a mocked plan).
run "plans_before_the_accounts_exist" {
  command = plan
}

run "pull_mode_gives_no_cluster_access" {
  command = apply

  variables {
    binauthz_policy    = false
    binauthz_attestors = []
    pull_mode          = true
  }

  assert {
    condition     = output.bootstrap.gke.pull_mode && output.bootstrap.gke.manager_user == null
    error_message = "In pull_mode, adx-manager must get no cluster viewer grant and no Kubernetes manager_user."
  }
}

# Models on Vertex AI: the api and worker get their own accounts, annotated on
# their ServiceAccounts, as with the two modules applied separately.
run "vertex_ai_access_reaches_both_halves" {
  command = apply

  variables {
    binauthz_policy    = false
    binauthz_attestors = []
    pull_mode          = true
    vertex_ai_access   = true
  }

  assert {
    condition     = contains(keys(module.gcp.gke.service_account_annotations), "api") && contains(keys(module.gcp.gke.service_account_annotations), "worker")
    error_message = "vertex_ai_access must give the api and worker their Workload Identity accounts."
  }
}
