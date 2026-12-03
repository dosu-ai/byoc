data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  region     = var.region

  # ARN prefixes, so the policies read like the resources they name.
  arn       = "arn:${local.partition}"
  in_region = "${local.region}:${local.account_id}"

  state_bucket_name   = coalesce(var.state_bucket_name, "adx-tofu-state-${local.account_id}-${local.region}")
  session_bucket_name = coalesce(var.session_bucket_name, "adx-sessions-${local.account_id}-${local.region}")
  search_bucket_name  = coalesce(var.search_bucket_name, "adx-search-${local.account_id}-${local.region}")

  # Names the base and ecs modules give their resources. adx-manager's
  # policies are scoped to them where AWS can scope by name.
  name                = "adx"
  database_identifier = "${local.name}-postgres"
  cluster_name        = local.name
  log_group_prefix    = "/${local.name}"

  # runtime = "eks": the customer's cluster, and the namespace ADX runs in.
  eks         = var.runtime == "eks" && var.eks != null
  eks_cluster = local.eks ? "${local.arn}:eks:${local.in_region}:cluster/${var.eks.cluster_name}" : null
  namespace   = local.eks ? var.eks.namespace : null

  tags = merge({ "managed-by" = "adx-aws-bootstrap" }, var.tags)
}

# The identity Dosu acts as. It has no keys or users: Dosu's control-plane
# role assumes it, for an hour at most, presenting your external ID.
resource "aws_iam_role" "manager" {
  name                 = "adx-manager"
  description          = "Dosu manages ADX's infrastructure as this role. Created by adx-aws-bootstrap."
  max_session_duration = 3600
  permissions_boundary = var.permissions_boundary_arn
  tags                 = local.tags

  # Dosu's way in. With dosu_access = false the statement denies instead,
  # and no one can assume the role. Sessions Dosu already holds last up to
  # an hour; the IAM console's "Revoke active sessions" ends them at once.
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "Dosu"
        Effect    = var.dosu_access ? "Allow" : "Deny"
        Principal = { AWS = var.dosu_role_arn }
        Action    = "sts:AssumeRole"
        Condition = { StringEquals = { "sts:ExternalId" = var.external_id } }
      },
      {
        # Lets Dosu name the person or job behind each session, which
        # CloudTrail records with every call. AWS checks it apart from
        # AssumeRole and without the external ID, so it can't carry that
        # condition; it grants nothing without AssumeRole.
        Sid       = "DosuSourceIdentity"
        Effect    = var.dosu_access ? "Allow" : "Deny"
        Principal = { AWS = var.dosu_role_arn }
        Action    = "sts:SetSourceIdentity"
      },
    ]
  })

  lifecycle {
    precondition {
      condition     = data.aws_region.current.region == var.region
      error_message = "The provider is configured for ${data.aws_region.current.region}, but region is ${var.region}."
    }
    precondition {
      condition     = (var.runtime == "eks") == (var.eks != null)
      error_message = "Set eks, the cluster's settings, with runtime = \"eks\" and only then."
    }
  }
}

# What adx-manager may do (permissions.tf), one managed policy per group:
# a managed policy holds at most 6,144 characters.
resource "aws_iam_policy" "manager" {
  # IAM refuses a policy with no statements: on EKS in pull mode, compute has none.
  for_each = { for name, statements in local.manager_policies : name => statements if length(statements) > 0 }

  name        = "adx-manager-${each.key}"
  description = "What Dosu may do to run ADX: ${each.key}. Created by adx-aws-bootstrap; see permissions.tf there."
  policy      = jsonencode({ Version = "2012-10-17", Statement = each.value })
  tags        = local.tags

  lifecycle {
    precondition {
      condition     = length(jsonencode({ Version = "2012-10-17", Statement = each.value })) <= 6144
      error_message = "The adx-manager-${each.key} policy is over IAM's 6,144 characters; split it."
    }
    precondition {
      condition     = length(local.broad_in_allow) == 0
      error_message = "adx-manager would hold a whole service it must not: ${join(", ", local.broad_in_allow)}."
    }
    precondition {
      condition     = length(local.denied_in_allow) == 0
      error_message = "adx-manager's policies allow what its guardrails deny: ${join(", ", local.denied_in_allow)}."
    }
  }
}

# What adx-manager must never do (guardrails.tf). An explicit deny wins over
# any allow, so these hold even if a policy above is loosened.
resource "aws_iam_policy" "manager_guardrails" {
  for_each = local.guardrail_policies

  name        = "adx-manager-guardrails-${each.key}"
  description = "What Dosu must never do in this account: ${each.key}. Created by adx-aws-bootstrap; see guardrails.tf there."
  policy      = jsonencode({ Version = "2012-10-17", Statement = each.value })
  tags        = local.tags

  lifecycle {
    precondition {
      condition     = length(jsonencode({ Version = "2012-10-17", Statement = each.value })) <= 6144
      error_message = "The adx-manager-guardrails-${each.key} policy is over IAM's 6,144 characters; split it."
    }
  }
}

resource "aws_iam_role_policy_attachment" "manager" {
  for_each = merge(
    { for name, policy in aws_iam_policy.manager : "allow-${name}" => policy.arn },
    { for name, policy in aws_iam_policy.manager_guardrails : "deny-${name}" => policy.arn },
  )

  role       = aws_iam_role.manager.name
  policy_arn = each.value
}

# No bucket or object in the account can be made public, whatever a bucket's
# own settings say. adx-manager can't change this (guardrails.tf).
resource "aws_s3_account_public_access_block" "this" {
  count = var.block_public_s3 ? 1 : 0

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
