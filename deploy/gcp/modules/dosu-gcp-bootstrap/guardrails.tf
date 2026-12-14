# What dosu-manager must never be able to do. The custom role's preconditions
# check permissions.tf against these, so a plan fails before a change that
# breaks one of them reaches a customer's project.

locals {
  # A permission is withheld when it equals one of these or starts with one
  # that ends in a dot.
  withheld_permissions = [
    # Session data: no object in any bucket. The state bucket is granted on
    # that bucket alone (state.tf).
    "storage.objects.",
    "storage.buckets.setIamPolicy",

    # Database contents.
    "cloudsql.instances.connect",
    "cloudsql.instances.login",
    "cloudsql.instances.export",
    "cloudsql.instances.import",
    "cloudsql.instances.executeSql",
    "cloudsql.instances.clone",
    "cloudsql.backupRuns.export",
    # Setting a password would let Dosu sign in with it.
    "cloudsql.users.update",
    "cloudsql.users.create",

    # Secret values, choosing them, and granting anyone access to them.
    "secretmanager.versions.access",
    "secretmanager.versions.add",
    "secretmanager.secrets.setIamPolicy",

    # IAM: no project policy, no roles, no keys, no new identities, and no
    # tokens for other accounts.
    "resourcemanager.projects.setIamPolicy",
    "iam.roles.",
    "iam.serviceAccountKeys.",
    "iam.serviceAccounts.create",
    "iam.serviceAccounts.delete",
    "iam.serviceAccounts.setIamPolicy",
    "iam.serviceAccounts.getAccessToken",
    "iam.serviceAccounts.getOpenIdToken",
    "iam.serviceAccounts.signBlob",
    "iam.serviceAccounts.signJwt",
    "iam.serviceAccounts.implicitDelegation",

    # The image signature check, and the org policy that makes Cloud Run
    # apply it.
    "binaryauthorization.",
    "orgpolicy.",

    # Turning services on or off.
    "serviceusage.services.enable",
    "serviceusage.services.disable",

    # Keys: none at all. Using one decrypts, destroying one destroys the
    # data, and a key's IAM policy can grant either. The bootstrap creates
    # and grants the CMEK key (kms.tf).
    "cloudkms.",

    # GKE: Kubernetes objects through IAM (Secrets, exec, pods), which would
    # go around dosu-k8s-bootstrap's Role, and the cluster itself. dosu-manager
    # gets roles/container.clusterViewer instead
    # (gke.tf).
    "container.",

    # Logs can hold customer data. The support window (support.tf) lets
    # Dosu read them, until a time the customer sets, outside this role.
    "logging.logEntries.",
    "logging.privateLogEntries.",
  ]

  # The only resource IAM policies the role may change, and why.
  allowed_set_iam_policy = [
    # Cloud Run gates turning off the invoker check on it, so the load
    # balancer can reach the services. It controls who may call them.
    "run.services.setIamPolicy",
  ]

  withheld_in_role = sort([
    for p in local.manager_permissions : p
    if anytrue([for w in local.withheld_permissions : endswith(w, ".") ? startswith(p, w) : p == w])
  ])

  unexpected_set_iam_policy = sort([
    for p in local.manager_permissions : p
    if endswith(p, ".setIamPolicy") && !contains(local.allowed_set_iam_policy, p)
  ])
}
