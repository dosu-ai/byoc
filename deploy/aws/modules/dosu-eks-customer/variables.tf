variable "name" {
  description = "What the installation's resources and Kubernetes objects are named after (dosu-aws-bootstrap's and dosu-k8s-bootstrap's name). Installations made before the rename to Dosu keep \"adx\"."
  type        = string
  default     = "dosu"
}

variable "region" {
  description = "The region Dosu runs in, the cluster's. The aws provider must be configured for it."
  type        = string
}

variable "dosu_role_arn" {
  description = "Dosu's control-plane role. Dosu gives you this value."
  type        = string
}

variable "external_id" {
  description = "Your external ID, unique to your installation. Dosu gives you this value."
  type        = string
}

variable "dosu_access" {
  description = "Whether Dosu can assume adx-manager. Set to false and apply to revoke Dosu's access; the installation keeps running."
  type        = bool
  default     = true
}

variable "cluster_name" {
  description = "Your EKS cluster, in this account and region. Its authentication mode must allow access entries, and the EKS Pod Identity Agent must run on it."
  type        = string
}

variable "oidc_provider_arn" {
  description = "The cluster's IAM OIDC provider. The External Secrets Operator reads the installation's secrets through it, as the ServiceAccount adx-secrets in the installation's namespace only (IRSA)."
  type        = string
}

variable "domain" {
  description = "The installation's domain. adx-manager may change Route 53 records only for it and the names under it. Null: none, and the installation's DNS stays yours."
  type        = string
  default     = null
}

variable "eks_auto_mode" {
  description = "Whether the cluster runs EKS Auto Mode. With it, this creates the IngressClass alb for Auto Mode's load balancer controller; without it, the AWS Load Balancer Controller's chart has made one."
  type        = bool
}

variable "pull_mode" {
  description = "Your own Argo CD or Flux installs the Dosu Helm chart. When true, adx-manager gets no EKS access entry and no Kubernetes Role/RoleBinding in the cluster."
  type        = bool
  default     = false
}

variable "image_repository" {
  description = "The only repository the installation's pods may run images from: Dosu's, 961884801455.dkr.ecr.us-west-2.amazonaws.com/dosu-adx, or your mirror of it, without a tag."
  type        = string
  default     = "961884801455.dkr.ecr.us-west-2.amazonaws.com/dosu-adx"
}

variable "admission_mode" {
  description = "\"warn\" admits a pod that breaks the installation's admission policies, and warns and audit-logs it; \"deny\" refuses it. Start with warn, then deny after a clean upgrade."
  type        = string
  default     = "warn"
}

variable "create_kms_key" {
  description = "Create a customer managed KMS key for the installation's data. Leave false to use kms_key_arn, or neither for AWS managed keys."
  type        = bool
  default     = false
}

variable "kms_key_arn" {
  description = "Your own KMS key for the installation's data, as an ARN."
  type        = string
  default     = null
}

variable "block_public_s3" {
  description = "Turn on S3 Block Public Access for the whole account. Off by default here, since the cluster's account is usually shared: turn it on if you mean to, or if your organization sets it already."
  type        = bool
  default     = false
}

variable "permissions_boundary_arn" {
  description = "A permissions boundary for every role this creates, if your organization requires one."
  type        = string
  default     = null
}

variable "tags" {
  description = "Tags for the AWS resources this creates."
  type        = map(string)
  default     = {}
}

variable "support_window_expires" {
  description = "Open a support window until this time, as an RFC 3339 timestamp such as \"2026-12-12T17:00:00Z\", at most 7 days ahead: adx-manager may read the installation's CloudWatch log groups (support_window_log_groups) until then. Null keeps it closed; it closes by itself at that time. See dosu-aws-bootstrap's support.tf."
  type        = string
  default     = null
}

variable "support_window_log_groups" {
  description = "The CloudWatch log groups adx-manager may read while the support window is open. Needed with support_window_expires: groups that hold only the installation's namespace's logs, which your cluster ships to CloudWatch. Container Insights' /aws/containerinsights/CLUSTER/application holds every namespace's, so don't name it on a shared cluster."
  type        = list(string)
  default     = null
}
