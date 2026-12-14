# runtime = "eks": what the cluster needs from IAM, all granted here, by you.
# dosu-manager can change none of it (guardrails.tf denies the EKS APIs that
# grant access, NoClusterAccess).
#
#   - dosu-manager's access entry, which maps the role to a Kubernetes group
#     and nothing more: no AWS access policy is associated with it.
#     dosu-k8s-bootstrap's RoleBinding in the installation's namespace is the whole grant.
#   - The Pod Identity associations of the workloads that call AWS, each role
#     trusted for its own namespace and ServiceAccount only.
#   - dosu-secrets, which the External Secrets Operator reads the installation's secrets as.

locals {
  # The ServiceAccount each role is for, as dosu-k8s-bootstrap names them.
  service_accounts = { for name, w in local.runtime_workloads : name => "${local.name}-${replace(name, "_", "-")}" }

  # EKS Pod Identity assumes the role for a pod, tagging the session with the
  # pod's cluster, namespace and ServiceAccount. The trust takes only those
  # tags, so a wrong association can't hand the role to another
  # ServiceAccount, namespace or cluster.
  pod_identity_trust = local.eks ? { for name, sa in local.service_accounts : name => jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "PodIdentity"
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
      Condition = {
        StringEquals = {
          "aws:SourceAccount"                         = local.account_id
          "aws:RequestTag/eks-cluster-arn"            = local.eks_cluster
          "aws:RequestTag/kubernetes-namespace"       = local.namespace
          "aws:RequestTag/kubernetes-service-account" = sa
        }
        ArnEquals = { "aws:SourceArn" = local.eks_cluster }
      }
    }]
  }) } : {}

  # How the External Secrets Operator becomes dosu-secrets. It can't use Pod
  # Identity for a ServiceAccount other than its controller's.
  #   irsa: as the ServiceAccount dosu-secrets in the installation's namespace, through the
  #     cluster's OIDC provider. Nothing outside the namespace can.
  #   controller: the controller's own role assumes dosu-secrets, which any
  #     SecretStore in the cluster can ask it to.
  secrets_reader = !local.eks ? null : (
    var.eks.oidc_provider_arn != null ? "irsa" : (
      var.eks.external_secrets_controller_role_arn != null ? "controller" : null
    )
  )
  oidc_issuer = local.secrets_reader == "irsa" ? split("oidc-provider/", var.eks.oidc_provider_arn)[1] : null

  secrets_trust = {
    irsa = local.secrets_reader == "irsa" ? jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Sid       = "ExternalSecretsIrsa"
        Effect    = "Allow"
        Principal = { Federated = var.eks.oidc_provider_arn }
        Action    = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "${local.oidc_issuer}:sub" = "system:serviceaccount:${local.namespace}:${local.name}-secrets"
            "${local.oidc_issuer}:aud" = "sts.amazonaws.com"
          }
        }
      }]
    }) : null
    controller = local.secrets_reader == "controller" ? jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Sid       = "ExternalSecretsController"
        Effect    = "Allow"
        Principal = { AWS = var.eks.external_secrets_controller_role_arn }
        Action    = ["sts:AssumeRole", "sts:TagSession"]
      }]
    }) : null
  }

  # dosu-k8s-bootstrap's secret_store_provider and service_account_annotations
  # for the role above.
  secret_store_provider = local.secrets_reader == null ? null : {
    aws = merge(
      { service = "SecretsManager", region = local.region },
      local.secrets_reader == "irsa" ? { auth = { jwt = { serviceAccountRef = { name = "${local.name}-secrets" } } } } : {},
      local.secrets_reader == "controller" ? { role = aws_iam_role.secrets[0].arn } : {},
    )
  }
  service_account_annotations = local.secrets_reader == "irsa" ? { secrets = { "eks.amazonaws.com/role-arn" = aws_iam_role.secrets[0].arn } } : {}
}

resource "aws_eks_access_entry" "manager" {
  count = local.eks && !try(var.eks.pull_mode, false) ? 1 : 0

  cluster_name  = var.eks.cluster_name
  principal_arn = aws_iam_role.manager.arn
  type          = "STANDARD"
  # The session name lands in the cluster's audit log beside each request.
  user_name         = "${local.name}-manager:{{SessionName}}"
  kubernetes_groups = [local.manager_group]
  tags              = local.tags
}

resource "aws_eks_pod_identity_association" "this" {
  for_each = local.eks ? local.service_accounts : {}

  cluster_name    = var.eks.cluster_name
  namespace       = local.namespace
  service_account = each.value
  role_arn        = aws_iam_role.task[each.key].arn
  tags            = local.tags
}

resource "aws_iam_role" "secrets" {
  count = local.secrets_reader == null ? 0 : 1

  name                 = "${local.name}-secrets"
  description          = "The External Secrets Operator reads the installation's secrets as this role, into its namespace. Created by dosu-aws-bootstrap."
  max_session_duration = 3600
  permissions_boundary = var.permissions_boundary_arn
  tags                 = local.tags

  assume_role_policy = local.secrets_trust[local.secrets_reader]
}

# Reads every Dosu secret, and writes none: the installation's jobs write them as
# dosu-migrate and dosu-seshi, and you write the provided ones.
resource "aws_iam_role_policy" "secrets" {
  count = local.secrets_reader == null ? 0 : 1

  name = local.name
  role = aws_iam_role.secrets[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [{
        Sid      = "ReadSecrets"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
        Resource = "${local.secret_arn_prefix}*"
      }],
      local.secrets_kms,
    )
  })
}

# The cluster, read to stop the plan on what would otherwise fail later and
# further from its cause: an authentication mode without access entries
# (dosu-manager's entry is refused), or an OIDC provider that isn't the
# cluster's (the External Secrets Operator can't become dosu-secrets, and its
# SecretStore never turns Valid).
data "aws_eks_cluster" "this" {
  count = local.eks ? 1 : 0
  name  = var.eks.cluster_name

  lifecycle {
    postcondition {
      condition     = contains(["API", "API_AND_CONFIG_MAP"], try(self.access_config[0].authentication_mode, ""))
      error_message = "The cluster's authentication mode must allow access entries (API or API_AND_CONFIG_MAP): aws eks update-cluster-config --name ${var.eks.cluster_name} --access-config authenticationMode=API_AND_CONFIG_MAP"
    }
    postcondition {
      condition     = local.oidc_issuer == null || trimprefix(try(self.identity[0].oidc[0].issuer, ""), "https://") == local.oidc_issuer
      error_message = "eks.oidc_provider_arn isn't the cluster's IAM OIDC provider: its issuer must be the cluster's (aws eks describe-cluster --name ${var.eks.cluster_name} --query cluster.identity.oidc.issuer)."
    }
  }
}
