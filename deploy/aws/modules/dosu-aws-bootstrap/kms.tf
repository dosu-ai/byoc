# The customer managed key, if any: yours (kms_key_arn) or one the bootstrap
# creates (create_kms_key). Either way you administer it. dosu-manager may use
# it only through S3, RDS and EFS (permissions.tf), never to decrypt directly,
# and may not change its policy or delete it (guardrails.tf).

locals {
  # Known when planning, unlike the key's ARN when the bootstrap creates it.
  use_kms     = var.create_kms_key || var.kms_key_arn != null
  kms_key_arn = var.create_kms_key ? aws_kms_key.this[0].arn : var.kms_key_arn
}

# Destroying the bootstrap schedules this key for deletion after 30 days, and
# with it everything it encrypts: tear down Dosu first.
resource "aws_kms_key" "this" {
  count = var.create_kms_key ? 1 : 0

  description             = "The installation's data: state, database, session bucket, secrets and EFS. Created by dosu-aws-bootstrap."
  enable_key_rotation     = true
  deletion_window_in_days = 30
  tags                    = local.tags

  # The default key policy: the account administers the key, and IAM
  # policies grant its use. Those are the bootstrap's, in permissions.tf and
  # runtime.tf.
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AccountAdministers"
      Effect    = "Allow"
      Principal = { AWS = "${local.arn}:iam::${local.account_id}:root" }
      Action    = "kms:*"
      Resource  = "*"
    }]
  })

  lifecycle {
    precondition {
      condition     = var.kms_key_arn == null
      error_message = "Set kms_key_arn or create_kms_key, not both."
    }
  }
}

resource "aws_kms_alias" "this" {
  count = var.create_kms_key ? 1 : 0

  name          = "alias/${local.name}"
  target_key_id = aws_kms_key.this[0].key_id
}
