variable "name" {
  description = "What the installation's Kubernetes objects are named after: the ServiceAccounts (NAME-api, NAME-worker…), the Secrets (NAME-secrets, NAME-seshi-tokens), the SecretStore NAME, the manager's Role, and the namespace when namespace is null. Must match the chart's name value. Installations made before the rename to Dosu keep \"adx\"."
  type        = string
  default     = "dosu"

  validation {
    condition     = can(regex("^[a-z]([-a-z0-9]{0,18}[a-z0-9])?$", var.name))
    error_message = "name must be a lowercase DNS label of at most 20 characters."
  }
}

variable "namespace" {
  description = "The namespace Dosu runs in. The module creates it. Two installations in one cluster each take their own namespace. Null: name."
  type        = string
  default     = null

  validation {
    condition     = var.namespace == null || can(regex("^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$", var.namespace))
    error_message = "namespace must be a DNS label: lowercase letters, digits and hyphens, at most 63 characters."
  }
}

variable "manager_group" {
  description = "The Kubernetes group Dosu's deploy identity (adx-manager) is in. On EKS the access entry maps the adx-manager IAM role to it. Empty: NAME:manager, as the AWS bootstrap's access entry. Null on GKE (manager_user instead), and in pull mode, where your own Argo CD or Flux installs the chart and Dosu has no access to the cluster."
  type        = string
  default     = ""
}

variable "manager_user" {
  description = "The Kubernetes user name Dosu's deploy identity has, when it isn't in a group: on GKE, adx-manager's email (dosu-gcp-bootstrap's gke.manager_user). Null otherwise."
  type        = string
  default     = null
}

variable "extra_manager_rules" {
  description = "More namespaced resources adx-manager may manage, for the chart's extraObjects: for example GKE's HealthCheckPolicy, GCPBackendPolicy and GCPGatewayPolicy (api_groups = [\"networking.gke.io\"]). Never the core group, RBAC, admission, External Secrets or a wildcard."
  type = list(object({
    api_groups = list(string)
    resources  = list(string)
  }))
  default = []

  validation {
    condition = alltrue([for r in var.extra_manager_rules : length(r.api_groups) > 0 && length(r.resources) > 0 && alltrue([
      for g in r.api_groups : !contains(["", "*", "rbac.authorization.k8s.io", "admissionregistration.k8s.io", "external-secrets.io", "generators.external-secrets.io", "certificates.k8s.io", "authentication.k8s.io", "authorization.k8s.io"], g)
    ]) && alltrue([for res in r.resources : res != "*" && !strcontains(res, "/")])])
    error_message = "extra_manager_rules may not name the core group, RBAC, admission, External Secrets, authentication, certificates, a wildcard or a subresource."
  }
}

variable "secrets_provider" {
  description = "How the installation's Secrets are filled. \"kubernetes\": the jobs write Kubernetes Secrets in the namespace. \"external-secrets\": the External Secrets Operator copies them from your cloud's secret store, through the SecretStore this module creates."
  type        = string
  default     = "kubernetes"

  validation {
    condition     = contains(["kubernetes", "external-secrets"], var.secrets_provider)
    error_message = "secrets_provider must be \"kubernetes\" or \"external-secrets\"."
  }
}

variable "secret_store_provider" {
  description = "With external-secrets: the SecretStore's spec.provider, as the External Secrets Operator documents it for your cloud (for example { aws = { service = \"SecretsManager\", region = \"us-west-2\", auth = … } }). The cloud's own bootstrap gives this value. Its identity must read only the installation's secrets."
  type        = any
  default     = null
}

variable "external_secrets_api_version" {
  description = "The External Secrets Operator API version for SecretStore and ExternalSecret."
  type        = string
  default     = "external-secrets.io/v1"
}

variable "image_repository" {
  description = "The only repository the installation's pods may run images from, without a tag: ghcr.io/dosu-ai/dosu-adx, or your mirror of it. Every image must be pinned by digest (REPOSITORY@sha256:…)."
  type        = string
  default     = "ghcr.io/dosu-ai/dosu-adx"

  validation {
    condition     = can(regex("^[a-z0-9.-]+(:[0-9]+)?(/[a-z0-9._-]+)+$", var.image_repository))
    error_message = "image_repository must be a registry and repository, such as ghcr.io/dosu-ai/dosu-adx, with no tag or digest."
  }
}

variable "admission_mode" {
  description = "What the installation's admission policies do with a pod that breaks them. \"warn\": admit it, and warn and audit-log it. \"deny\": refuse it. Start with warn, check the audit log for warnings across an upgrade, then deny."
  type        = string
  default     = "warn"

  validation {
    condition     = contains(["warn", "deny"], var.admission_mode)
    error_message = "admission_mode must be \"warn\" or \"deny\"."
  }
}

variable "service_account_annotations" {
  description = "Annotations per ServiceAccount, by its name without the NAME- prefix (seshi, seshi-worker, migrate, secrets…): for example GKE Workload Identity's iam.gke.io/gcp-service-account, or IRSA's eks.amazonaws.com/role-arn. EKS Pod Identity needs none."
  type        = map(map(string))
  default     = {}
}

variable "extra_secret_keys" {
  description = "More keys of the dosu-secrets Secret a workload may read, by component (seshi, seshi-worker, api…): for example the static S3 keys seshi uses on a cluster with no cloud identity."
  type        = map(list(string))
  default     = {}
}

variable "data_claim_name" {
  description = "The PersistentVolumeClaim the installation's api and worker may share for /data, when you give them one. Null: NAME-data."
  type        = string
  default     = null
}

variable "gateway_api" {
  description = "Let adx-manager manage HTTPRoutes and Gateways in the namespace (the chart renders a route, and optionally its Gateway, instead of an Ingress). Needs the Gateway API CRDs."
  type        = bool
  default     = false
}

variable "prometheus_operator" {
  description = "Let adx-manager manage PrometheusRules and ServiceMonitors (the chart's alerts). Needs the Prometheus Operator CRDs."
  type        = bool
  default     = false
}

variable "labels" {
  description = "Labels for everything this module creates."
  type        = map(string)
  default     = {}
}

variable "cloud_token_audiences" {
  description = "Audiences of the ServiceAccount tokens a cloud's pod identity adds to pods (a projected volume): EKS Pod Identity's, IRSA's and Azure Workload Identity's by default. A token for one of these can't call the Kubernetes API. Never add the API server's own audience."
  type        = list(string)
  default     = ["pods.eks.amazonaws.com", "sts.amazonaws.com", "api://AzureADTokenExchange"]

  validation {
    condition     = alltrue([for a in var.cloud_token_audiences : a != "" && !can(regex("kubernetes\\.default", a))])
    error_message = "cloud_token_audiences must not hold an empty audience or the API server's."
  }
}

variable "eks_auto_mode_ingress_class" {
  description = "Create the IngressClass alb, internet-facing, for EKS Auto Mode's built-in load balancer controller (eks.amazonaws.com/alb). Auto Mode makes none, and without one the chart's Ingress gets no load balancer. Leave false with the AWS Load Balancer Controller, whose chart makes its own."
  type        = bool
  default     = false
}
