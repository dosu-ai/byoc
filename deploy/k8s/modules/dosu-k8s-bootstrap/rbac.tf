# What dosu-manager may do in the cluster: the installation's namespace and nothing else.
# Kubernetes RBAC has no denies, so this list is the whole grant. Never
# granted: Secrets (in Kubernetes, list and watch return their values),
# ServiceAccounts and their tokens, Roles and RoleBindings (and bind,
# escalate, impersonate), exec, attach, port-forward, proxy, ephemeral
# containers, pod logs, deleting pods, and anything cluster-scoped.

locals {
  manager_rules = concat(
    [
      { api_groups = ["apps"], resources = ["deployments", "statefulsets"], verbs = ["get", "list", "watch", "create", "update", "patch", "delete"] },
      { api_groups = ["apps"], resources = ["replicasets", "controllerrevisions"], verbs = ["get", "list", "watch"] },
      { api_groups = ["batch"], resources = ["jobs", "cronjobs"], verbs = ["get", "list", "watch", "create", "update", "patch", "delete"] },
      # Helm keeps its release records in ConfigMaps (helm_driver = configmap),
      # since it can't write Secrets here.
      { api_groups = [""], resources = ["services", "configmaps", "persistentvolumeclaims"], verbs = ["get", "list", "watch", "create", "update", "patch", "delete"] },
      # Read only. Restarts are a rollout restart (a patch on the Deployment
      # or StatefulSet): deleting a seshi-worker pod on a node that stopped
      # answering is the one way to get two writers, so it isn't granted.
      { api_groups = [""], resources = ["pods", "events", "endpoints"], verbs = ["get", "list", "watch"] },
      { api_groups = ["events.k8s.io"], resources = ["events"], verbs = ["get", "list", "watch"] },
      { api_groups = ["networking.k8s.io"], resources = ["ingresses", "networkpolicies"], verbs = ["get", "list", "watch", "create", "update", "patch", "delete"] },
      { api_groups = ["policy"], resources = ["poddisruptionbudgets"], verbs = ["get", "list", "watch", "create", "update", "patch", "delete"] },
      { api_groups = ["autoscaling"], resources = ["horizontalpodautoscalers"], verbs = ["get", "list", "watch", "create", "update", "patch", "delete"] },
    ],
    var.gateway_api ? [
      { api_groups = ["gateway.networking.k8s.io"], resources = ["httproutes", "gateways"], verbs = ["get", "list", "watch", "create", "update", "patch", "delete"] },
    ] : [],
    [for r in var.extra_manager_rules : { api_groups = r.api_groups, resources = r.resources, verbs = ["get", "list", "watch", "create", "update", "patch", "delete"] }],
    var.secrets_provider == "external-secrets" ? [
      # Only through the SecretStore this module creates (policies.tf).
      { api_groups = ["external-secrets.io"], resources = ["externalsecrets"], verbs = ["get", "list", "watch", "create", "update", "patch", "delete"] },
    ] : [],
    var.prometheus_operator ? [
      { api_groups = ["monitoring.coreos.com"], resources = ["prometheusrules", "servicemonitors"], verbs = ["get", "list", "watch", "create", "update", "patch", "delete"] },
    ] : [],
  )

  # Who dosu-manager is in the cluster: a group (EKS's access entry), a user
  # (GKE: its email), or no one (pull mode).
  manager_subjects = concat(
    local.manager_group == null ? [] : [{ kind = "Group", name = local.manager_group }],
    var.manager_user == null ? [] : [{ kind = "User", name = var.manager_user }],
  )

  # The two jobs that write the installation's secrets, by name.
  job_rules = {
    ("${local.name}-migrate") = var.secrets_provider == "kubernetes" ? [
      # create can't be limited by name in RBAC: it lets init make
      # dosu-secrets when you haven't, and the secrets policy (policies.tf)
      # holds each job to its own Secret's name.
      { api_groups = [""], resources = ["secrets"], resource_names = [], verbs = ["create"] },
      { api_groups = [""], resources = ["secrets"], resource_names = [local.secret], verbs = ["get", "update"] },
      ] : [
      { api_groups = ["external-secrets.io"], resources = ["externalsecrets"], resource_names = [local.secret], verbs = ["get", "patch"] },
    ]
    ("${local.name}-seshi") = var.secrets_provider == "kubernetes" ? [
      { api_groups = [""], resources = ["secrets"], resource_names = [], verbs = ["create"] },
      { api_groups = [""], resources = ["secrets"], resource_names = [local.seshi_token], verbs = ["get", "update"] },
      ] : [
      { api_groups = ["external-secrets.io"], resources = ["externalsecrets"], resource_names = [local.seshi_token], verbs = ["get", "patch"] },
    ]
  }
}

resource "kubernetes_role_v1" "manager" {
  count = length(local.manager_subjects) > 0 ? 1 : 0

  metadata {
    name      = "${local.name}-manager"
    namespace = kubernetes_namespace_v1.adx.metadata[0].name
    labels    = local.labels
  }

  dynamic "rule" {
    for_each = local.manager_rules
    content {
      api_groups = rule.value.api_groups
      resources  = rule.value.resources
      verbs      = rule.value.verbs
    }
  }
}

resource "kubernetes_role_binding_v1" "manager" {
  count = length(local.manager_subjects) > 0 ? 1 : 0

  metadata {
    name      = "${local.name}-manager"
    namespace = kubernetes_namespace_v1.adx.metadata[0].name
    labels    = local.labels
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.manager[0].metadata[0].name
  }
  dynamic "subject" {
    for_each = local.manager_subjects
    content {
      kind      = subject.value.kind
      name      = subject.value.name
      api_group = "rbac.authorization.k8s.io"
    }
  }
}

resource "kubernetes_role_v1" "job" {
  for_each = local.job_rules

  metadata {
    name      = "${each.key}-secrets"
    namespace = kubernetes_namespace_v1.adx.metadata[0].name
    labels    = local.labels
  }

  dynamic "rule" {
    for_each = each.value
    content {
      api_groups     = rule.value.api_groups
      resources      = rule.value.resources
      resource_names = rule.value.resource_names
      verbs          = rule.value.verbs
    }
  }
}

resource "kubernetes_role_binding_v1" "job" {
  for_each = local.job_rules

  metadata {
    name      = "${each.key}-secrets"
    namespace = kubernetes_namespace_v1.adx.metadata[0].name
    labels    = local.labels
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.job[each.key].metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.adx[each.key].metadata[0].name
    namespace = kubernetes_namespace_v1.adx.metadata[0].name
  }
}
