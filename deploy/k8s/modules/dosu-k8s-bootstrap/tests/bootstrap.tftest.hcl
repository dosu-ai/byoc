# Runs the module against a mocked provider: no cluster, nothing created.
# Runs apply rather than plan, so computed values are known.
#   tofu test        (or terraform test)
# The kind test (deploy/k8s/tests/bootstrap_kind.py) applies it to a real
# cluster and checks adx-manager's access and the policies there.

mock_provider "kubernetes" {}

override_resource {
  target = kubernetes_manifest.workload_policy
  values = { object = {} }
}
override_resource {
  target = kubernetes_manifest.workload_binding
  values = { object = {} }
}
override_resource {
  target = kubernetes_manifest.secret_policy
  values = { object = {} }
}
override_resource {
  target = kubernetes_manifest.secret_binding
  values = { object = {} }
}
override_resource {
  target = kubernetes_manifest.secret_store
  values = { object = {} }
}
override_resource {
  target = kubernetes_manifest.external_secret_policy
  values = { object = {} }
}
override_resource {
  target = kubernetes_manifest.external_secret_binding
  values = { object = {} }
}

run "defaults" {
  command = apply

  assert {
    condition     = kubernetes_namespace_v1.adx.metadata[0].labels["pod-security.kubernetes.io/enforce"] == "restricted"
    error_message = "The namespace must enforce Pod Security restricted."
  }

  assert {
    condition     = length(kubernetes_ingress_class_v1.auto_mode) == 0 && length(kubernetes_manifest.auto_mode_ingress_class_params) == 0
    error_message = "No IngressClass unless asked for."
  }

  assert {
    condition     = length(kubernetes_service_account_v1.adx) == 8 && !contains(keys(kubernetes_service_account_v1.adx), "dosu-secrets")
    error_message = "Eight ServiceAccounts in kubernetes mode, and no dosu-secrets."
  }

  assert {
    condition     = alltrue([for sa in kubernetes_service_account_v1.adx : sa.automount_service_account_token == false])
    error_message = "No ServiceAccount mounts its token by default."
  }

  # adx-manager: never Secrets, RBAC, ServiceAccounts, exec and the like,
  # pod logs, or deleting pods.
  assert {
    condition = alltrue([for r in kubernetes_role_v1.manager[0].rule : length(setintersection(toset(r.resources), toset([
      "secrets", "serviceaccounts", "serviceaccounts/token", "roles", "rolebindings",
      "pods/exec", "pods/attach", "pods/portforward", "pods/proxy", "services/proxy", "pods/ephemeralcontainers", "pods/log",
    ]))) == 0])
    error_message = "adx-manager must not be granted Secrets, ServiceAccounts, RBAC, exec, attach, port-forward, proxy, ephemeral containers or logs."
  }

  assert {
    condition     = alltrue([for r in kubernetes_role_v1.manager[0].rule : !contains(r.resources, "pods") || length(setintersection(toset(r.verbs), toset(["create", "update", "patch", "delete", "deletecollection"]))) == 0])
    error_message = "adx-manager may only read pods."
  }

  assert {
    condition     = alltrue([for r in kubernetes_role_v1.manager[0].rule : length(setintersection(toset(r.verbs), toset(["*", "bind", "escalate", "impersonate"]))) == 0 && !contains(r.resources, "*") && !contains(r.api_groups, "*")])
    error_message = "adx-manager gets no wildcards, bind, escalate or impersonate."
  }

  assert {
    condition     = kubernetes_role_binding_v1.manager[0].subject[0].name == "dosu:manager" && kubernetes_role_binding_v1.manager[0].subject[0].kind == "Group"
    error_message = "The manager Role is bound to the group dosu:manager."
  }

  assert {
    condition = alltrue([for r in kubernetes_role_v1.job["dosu-seshi"].rule :
    contains(r.verbs, "create") ? length(coalesce(r.resource_names, [])) == 0 && toset(r.verbs) == toset(["create"]) : toset(r.resource_names) == toset(["dosu-seshi-tokens"])])
    error_message = "dosu-seshi may create Secrets, and read and update only dosu-seshi-tokens."
  }

  assert {
    condition     = length(kubernetes_manifest.workload_policy) == 3 && length(kubernetes_manifest.external_secret_policy) == 0 && length(kubernetes_manifest.secret_store) == 0
    error_message = "Three workload policies and no External Secrets objects in kubernetes mode."
  }

  assert {
    condition     = alltrue([for b in kubernetes_manifest.workload_binding : jsonencode(b.manifest.spec.validationActions) == jsonencode(["Warn", "Audit"])])
    error_message = "The policies warn by default."
  }

  assert {
    condition     = jsondecode(kubernetes_manifest.workload_policy["pods"].manifest.spec.variables[2].expression)["init"] == "dosu-migrate"
    error_message = "init runs as dosu-migrate."
  }

  assert {
    condition     = jsonencode(jsondecode(kubernetes_manifest.workload_policy["pods"].manifest.spec.variables[6].expression)) == jsonencode(["init", "seshi-tokens"])
    error_message = "Only init and seshi-tokens get a ServiceAccount token."
  }

  assert {
    condition     = !contains(jsondecode(kubernetes_manifest.workload_policy["pods"].manifest.spec.variables[4].expression)["dashboard"], "dosu-secrets/POSTGRES_PASSWORD")
    error_message = "The dashboard can't read the database password."
  }
}

run "deny_and_pull_mode" {
  command = apply

  variables {
    admission_mode = "deny"
    manager_group  = null
  }

  assert {
    condition     = alltrue([for b in kubernetes_manifest.workload_binding : jsonencode(b.manifest.spec.validationActions) == jsonencode(["Deny"])])
    error_message = "deny refuses."
  }

  assert {
    condition     = length(kubernetes_role_v1.manager) == 0 && length(kubernetes_role_binding_v1.manager) == 0
    error_message = "Pull mode gives Dosu nothing in the cluster."
  }
}

run "external_secrets" {
  command = apply

  variables {
    secrets_provider      = "external-secrets"
    secret_store_provider = { aws = { service = "SecretsManager", region = "us-west-2" } }
    service_account_annotations = {
      secrets = { "eks.amazonaws.com/role-arn" = "arn:aws:iam::123456789012:role/adx-secrets" }
    }
  }

  assert {
    condition     = contains(keys(kubernetes_service_account_v1.adx), "dosu-secrets") && kubernetes_service_account_v1.adx["dosu-secrets"].metadata[0].annotations["eks.amazonaws.com/role-arn"] == "arn:aws:iam::123456789012:role/adx-secrets"
    error_message = "dosu-secrets exists, with its annotations."
  }

  assert {
    condition     = length(kubernetes_manifest.secret_store) == 1 && length(kubernetes_manifest.external_secret_policy) == 1
    error_message = "A SecretStore and the ExternalSecret policy."
  }

  assert {
    condition     = contains([for v in kubernetes_manifest.external_secret_policy[0].manifest.spec.validations : v.expression], "!has(object.spec.target) || !has(object.spec.target.manifest)")
    error_message = "The ExternalSecret policy refuses generic targets (target.manifest)."
  }

  assert {
    condition     = alltrue([for r in kubernetes_role_v1.job["dosu-migrate"].rule : !contains(r.resources, "secrets") && toset(r.resource_names) == toset(["dosu-secrets"]) && toset(r.verbs) == toset(["get", "patch"])])
    error_message = "In external-secrets mode, init may only ask dosu-secrets' ExternalSecret to sync."
  }

  assert {
    condition     = anytrue([for r in kubernetes_role_v1.manager[0].rule : contains(r.resources, "externalsecrets")])
    error_message = "adx-manager manages ExternalSecrets in external-secrets mode."
  }
}

run "eks_auto_mode_ingress_class" {
  command = apply

  variables {
    eks_auto_mode_ingress_class = true
  }

  assert {
    condition = (
      kubernetes_ingress_class_v1.auto_mode[0].metadata[0].name == "alb" &&
      kubernetes_ingress_class_v1.auto_mode[0].spec[0].controller == "eks.amazonaws.com/alb" &&
      kubernetes_ingress_class_v1.auto_mode[0].spec[0].parameters[0].kind == "IngressClassParams" &&
      kubernetes_manifest.auto_mode_ingress_class_params[0].manifest.spec.scheme == "internet-facing"
    )
    error_message = "Auto Mode's IngressClass alb, for eks.amazonaws.com/alb, internet-facing."
  }
}

run "gke" {
  command = apply

  variables {
    manager_group         = null
    manager_user          = "adx-manager@acme-adx.iam.gserviceaccount.com"
    gateway_api           = true
    extra_manager_rules   = [{ api_groups = ["networking.gke.io"], resources = ["healthcheckpolicies", "gcpbackendpolicies", "gcpgatewaypolicies"] }]
    secrets_provider      = "external-secrets"
    secret_store_provider = { gcpsm = { projectID = "acme-adx" } }
    service_account_annotations = {
      secrets = { "iam.gke.io/gcp-service-account" = "adx-secrets@acme-adx.iam.gserviceaccount.com" }
    }
  }

  assert {
    condition     = length(kubernetes_role_binding_v1.manager[0].subject) == 1 && kubernetes_role_binding_v1.manager[0].subject[0].kind == "User" && kubernetes_role_binding_v1.manager[0].subject[0].name == "adx-manager@acme-adx.iam.gserviceaccount.com"
    error_message = "On GKE the Role is bound to adx-manager's email."
  }

  assert {
    condition     = anytrue([for r in kubernetes_role_v1.manager[0].rule : contains(r.resources, "gateways") && contains(r.api_groups, "gateway.networking.k8s.io")])
    error_message = "gateway_api lets adx-manager manage Gateways."
  }

  assert {
    condition     = anytrue([for r in kubernetes_role_v1.manager[0].rule : contains(r.api_groups, "networking.gke.io") && contains(r.resources, "healthcheckpolicies")])
    error_message = "extra_manager_rules become rules."
  }
}

run "rejects_extra_rules_on_secrets" {
  command = plan

  variables {
    extra_manager_rules = [{ api_groups = [""], resources = ["secrets"] }]
  }

  expect_failures = [var.extra_manager_rules]
}

run "external_secrets_needs_a_provider" {
  command = plan

  variables {
    secrets_provider = "external-secrets"
  }

  expect_failures = [kubernetes_manifest.secret_store]
}

run "rejects_a_tagged_repository" {
  command = plan

  variables {
    image_repository = "ghcr.io/dosu-ai/dosu-adx:latest"
  }

  expect_failures = [var.image_repository]
}

run "rejects_the_api_servers_audience" {
  command = plan

  variables {
    cloud_token_audiences = ["https://kubernetes.default.svc"]
  }

  expect_failures = [var.cloud_token_audiences]
}

run "rejects_an_unknown_component_in_extra_secret_keys" {
  command = plan

  variables {
    extra_secret_keys = { seshi_worker = ["SESHI_S3_ACCESS_KEY_ID"] }
  }

  expect_failures = [kubernetes_namespace_v1.adx]
}

run "names_everything_after_name" {
  command = apply

  assert {
    condition     = kubernetes_namespace_v1.adx.metadata[0].name == "dosu" && output.name == "dosu"
    error_message = "With no namespace, the namespace is name, dosu by default."
  }
  assert {
    condition     = contains(keys(kubernetes_service_account_v1.adx), "dosu-api") && contains(keys(kubernetes_role_v1.job), "dosu-migrate")
    error_message = "ServiceAccounts and the jobs' Roles are named dosu-*."
  }
}

run "keeps_an_installation_named_adx" {
  command = apply

  variables {
    name = "adx"
  }

  assert {
    condition     = kubernetes_namespace_v1.adx.metadata[0].name == "adx" && contains(keys(kubernetes_service_account_v1.adx), "adx-api") && kubernetes_role_v1.manager[0].metadata[0].name == "adx-manager"
    error_message = "name = \"adx\" keeps the namespace, ServiceAccounts and Role an installation made before the rename has."
  }
  assert {
    condition     = output.secrets.secrets == "adx-secrets" && output.secrets.seshi_tokens == "adx-seshi-tokens"
    error_message = "name = \"adx\" keeps the Secrets' names."
  }
}
