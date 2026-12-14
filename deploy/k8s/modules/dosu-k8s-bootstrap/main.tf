# The installation's namespace and its ServiceAccounts, applied once by the cluster's
# admin. Dosu deploys into the namespace as dosu-manager (rbac.tf) and can
# change none of what this module creates, as with IAM in dosu-aws-bootstrap.

locals {
  name            = var.name
  ns              = coalesce(var.namespace, var.name)
  data_claim_name = coalesce(var.data_claim_name, "${var.name}-data")
  manager_group   = var.manager_group == "" ? "${var.name}:manager" : var.manager_group
  labels          = merge({ "app.kubernetes.io/part-of" = "adx", "app.kubernetes.io/managed-by" = "dosu-k8s-bootstrap" }, var.labels)

  # The installation's Secrets, by name. Every key is a variable name from
  # the cloud bootstraps' secret lists. The jobs write dosu-secrets' generated
  # keys (init) and dosu-seshi-tokens (seshi-tokens); you write the provided
  # ones. In external-secrets mode the operator writes both.
  secret      = "${local.name}-secrets"
  seshi_token = "${local.name}-seshi-tokens"

  backend_keys = [
    "${local.secret}/POSTGRES_PASSWORD",
    "${local.secret}/JWT_SECRET",
    "${local.secret}/SUPABASE_API_KEY",
    "${local.secret}/SUPABASE_PUBLISHABLE_KEY",
    "${local.secret}/LOCAL_TOKEN_ENCRYPTION_KEY",
    "${local.secret}/OPENAI_API_KEY",
    "${local.secret}/ANTHROPIC_API_KEY",
    "${local.secret}/OPENROUTER_API_KEY",
    "${local.secret}/AZURE_AI_FOUNDRY_API_KEY",
    "${local.secret}/OPENAI_EMBEDDING_API_KEY",
    "${local.secret}/ADX_LICENSE_KEY",
    "${local.secret}/ADX_INSTALLATION_ID",
    "${local.seshi_token}/ADX_SESHI_ADMIN_TOKEN",
    "${local.seshi_token}/ADX_SESHI_SERVICE_TOKEN",
    "${local.seshi_token}/ADX_SESHI_SQL_TOKEN",
  ]

  # Each workload ("component", the pod's app.kubernetes.io/component label):
  # the ServiceAccount it must run as, its one command, the Secret keys it may
  # read as environment variables, and the keys of dosu-secrets it may mount
  # as files. The admission policies (policies.tf) hold every pod to its row,
  # as ECS's execution roles hold each task to its secrets.
  components = {
    gateway   = { sa = "${local.name}-gateway", env = [], files = [] }
    dashboard = { sa = "${local.name}-dashboard", env = ["${local.secret}/SUPABASE_PUBLISHABLE_KEY"], files = [] }
    api       = { sa = "${local.name}-api", env = local.backend_keys, files = [] }
    worker    = { sa = "${local.name}-worker", env = local.backend_keys, files = [] }
    auth = { sa = "${local.name}-auth", env = [
      "${local.secret}/SUPABASE_AUTH_ADMIN_PASSWORD",
      "${local.secret}/JWT_SECRET",
      "${local.secret}/GOTRUE_JWT_KEYS",
      "${local.secret}/GOTRUE_SAML_PRIVATE_KEY",
      "${local.secret}/GOOGLE_CLIENT_SECRET",
    ], files = [] }
    seshi        = { sa = "${local.name}-seshi", env = [], files = ["ADX_SEALING_KEY"] }
    seshi-worker = { sa = "${local.name}-seshi-worker", env = [], files = ["ADX_SEALING_KEY"] }
    seshi-tokens = { sa = "${local.name}-seshi", env = [], files = ["ADX_SEALING_KEY"] }
    init         = { sa = "${local.name}-migrate", env = [], files = [] }
    migrate      = { sa = "${local.name}-migrate", env = ["${local.secret}/POSTGRES_PASSWORD"], files = [] }
    first-admin = { sa = "${local.name}-migrate", env = [
      "${local.secret}/POSTGRES_PASSWORD",
      "${local.secret}/ADX_LICENSE_KEY",
    ], files = [] }
    sign-in = { sa = "${local.name}-migrate", env = [
      "${local.secret}/SUPABASE_API_KEY",
      "${local.secret}/OIDC_CLIENT_SECRET",
    ], files = [] }
  }

  # With the extra keys you allow, and the command each runs: the image's
  # entrypoint for it (image/run/<component>).
  rules = {
    for name, c in local.components : name => {
      sa      = c.sa
      command = "/opt/adx/image/run/${name}"
      env     = distinct(concat(c.env, [for key in lookup(var.extra_secret_keys, name, []) : "${local.secret}/${key}"]))
      files   = c.files
      # Only the two jobs that write Secrets (or ask the operator to sync
      # them) get a ServiceAccount token.
      token = contains(["init", "seshi-tokens"], name)
    }
  }

  service_accounts = toset(concat(distinct([for c in local.components : c.sa]), var.secrets_provider == "external-secrets" ? ["${local.name}-secrets"] : []))
}

resource "kubernetes_namespace_v1" "adx" {
  lifecycle {
    precondition {
      condition     = alltrue([for name in keys(var.extra_secret_keys) : contains(keys(local.components), name)])
      error_message = "extra_secret_keys takes components by name: ${join(", ", keys(local.components))}."
    }
  }

  metadata {
    name = local.ns
    labels = merge(local.labels, {
      # Pod Security "restricted": no privileged pods, host namespaces,
      # hostPath or root. Without it, creating a Deployment would be enough
      # to take over a node.
      "pod-security.kubernetes.io/enforce"         = "restricted"
      "pod-security.kubernetes.io/enforce-version" = "latest"
      "pod-security.kubernetes.io/warn"            = "restricted"
      "pod-security.kubernetes.io/audit"           = "restricted"
    })
  }
}

resource "kubernetes_service_account_v1" "adx" {
  for_each = local.service_accounts

  metadata {
    name        = each.value
    namespace   = kubernetes_namespace_v1.adx.metadata[0].name
    labels      = local.labels
    annotations = lookup(var.service_account_annotations, trimprefix(each.value, "${local.name}-"), {})
  }

  # Pods get a token only where the chart asks for one, and the admission
  # policies allow that only for the two jobs that need it.
  automount_service_account_token = false
}
