output "account_id" {
  description = "The ADX account."
  value       = local.account_id
}

output "region" {
  description = "The region ADX runs in."
  value       = var.region
}

output "manager_role_arn" {
  description = "The role Dosu assumes. Send this to Dosu."
  value       = aws_iam_role.manager.arn
}

output "state_bucket" {
  description = "The bucket for ADX's OpenTofu state. Send this to Dosu."
  value       = aws_s3_bucket.state.bucket
}

output "session_bucket" {
  description = "The name seshi's session bucket must have; the base module creates it."
  value       = local.session_bucket_name
}

output "search_bucket" {
  description = "The name seshi's LanceDB search index bucket must have; the base module creates it."
  value       = local.search_bucket_name
}

output "database_identifier" {
  description = "The name ADX's RDS instance must have; the first-run job may set its master password."
  value       = local.database_identifier
}

output "cluster_name" {
  description = "The name ADX's ECS cluster must have; the job runner may run tasks in it only."
  value       = local.cluster_name
}

output "log_group_prefix" {
  description = "ADX's log groups start with this; the execution roles may write to them only."
  value       = local.log_group_prefix
}

output "task_role_arns" {
  description = "Each workload's task role, which its code runs as. On EKS only seshi, seshi_worker and migrate have one, through Pod Identity."
  value       = { for name, role in aws_iam_role.task : name => role.arn }
}

output "execution_role_arns" {
  description = "Each workload's execution role, which ECS starts its tasks as; empty on EKS."
  value       = { for name, role in aws_iam_role.execution : name => role.arn }
}

output "seshi_sql_role_arn" {
  description = "The read-only IAM role adx-seshi assumes via STS for DuckDB SQL queries over the search bucket."
  value       = aws_iam_role.seshi_sql.arn
}

output "job_runner_role_arn" {
  description = "The role of the Lambda function that runs ADX's jobs during an apply; null on EKS."
  value       = one(aws_iam_role.job_runner[*].arn)
}

output "secret_arns" {
  description = "Every ADX secret, by the environment variable it fills."
  value       = { for env, secret in aws_secretsmanager_secret.this : env => secret.arn }
}

output "generated_secrets" {
  description = "The secrets ADX's first-run job fills."
  value       = sort([for env, s in local.secrets : env if s.source == "generated"])
}

output "provided_secrets" {
  description = "The secrets you fill, before the app's first apply: aws secretsmanager put-secret-value --secret-id NAME --secret-string VALUE."
  value       = { for env, s in local.secrets : env => local.secret_names[env] if s.source == "provided" }
}

output "kms_key_arn" {
  description = "The customer managed key ADX's data is encrypted with, or null. The base module takes it as kms_key_arn."
  value       = local.kms_key_arn
}

output "runtime" {
  description = "Where ADX's containers run: ecs or eks."
  value       = var.runtime
}

output "secret_names" {
  description = "Every ADX secret's name in Secrets Manager, by the environment variable it fills: the chart's secrets.externalSecrets.names on EKS."
  value       = local.secret_names
}

output "eks" {
  description = <<-EOT
    With runtime = "eks", what the cluster's side needs; null otherwise.
    secret_store_provider and service_account_annotations are
    adx-k8s-bootstrap's variables of those names; namespace and
    manager_group are its namespace and manager_group.
  EOT
  value = local.eks ? {
    cluster_name                = var.eks.cluster_name
    cluster_arn                 = local.eks_cluster
    namespace                   = local.namespace
    pull_mode                   = var.eks.pull_mode
    manager_group               = var.eks.pull_mode ? null : var.eks.manager_group
    secrets_role_arn            = one(aws_iam_role.secrets[*].arn)
    secret_store_provider       = local.secret_store_provider
    service_account_annotations = local.service_account_annotations
  } : null
}

output "support_window" {
  description = "Until when adx-manager may read ADX's log groups, and which, or null when the window is closed."
  value       = local.support_window_open ? { expires = var.support_window_expires, log_groups = local.support_window_log_groups } : null
}
