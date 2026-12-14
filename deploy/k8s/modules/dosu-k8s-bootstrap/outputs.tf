output "namespace" {
  description = "The installation's namespace: the chart's release namespace."
  value       = kubernetes_namespace_v1.adx.metadata[0].name
}

output "service_accounts" {
  description = "The ServiceAccounts, by component. The chart runs each workload as its own (serviceAccount.create = false)."
  value       = { for name, rule in local.rules : name => rule.sa }
}

output "secrets" {
  description = "The Secrets the chart reads, and who fills them. In kubernetes mode, create dosu-secrets with the provided keys before the first install (or add them after); init fills the generated ones."
  value = {
    secrets      = local.secret
    seshi_tokens = local.seshi_token
    mode         = var.secrets_provider
  }
}

output "admission_mode" {
  description = "Whether the admission policies warn or deny."
  value       = var.admission_mode
}

output "name" {
  description = "What the installation's objects are named after: the chart's name value."
  value       = var.name
}
