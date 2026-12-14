variable "name" {
  description = "What the installation's resources are named after: the IAM roles (NAME-manager, NAME-api…), the secrets (NAME-…), the buckets' default names, the KMS alias, the database, ECS cluster and log groups, and the namespace on EKS. Dosu's stacks read it from the bootstrap output. Installations made before the rename to Dosu keep \"adx\": changing it replaces all of them."
  type        = string
  default     = "dosu"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,9}$", var.name))
    error_message = "name must be 2 to 10 lowercase letters and digits, starting with a letter."
  }
}

variable "region" {
  description = "The region Dosu runs in. The provider must be configured for it: NAME-manager can act in this region only."
  type        = string

  validation {
    condition     = can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]$", var.region))
    error_message = "region must be an AWS region name, such as us-west-2."
  }
}

variable "dosu_role_arn" {
  description = "Dosu's control-plane role. It may assume NAME-manager, with external_id, and nothing else. Dosu gives you this value."
  type        = string

  validation {
    condition     = can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:role/.+$", var.dosu_role_arn))
    error_message = "dosu_role_arn must be an IAM role ARN, arn:aws:iam::ACCOUNT:role/NAME."
  }
}

variable "external_id" {
  description = "The external ID Dosu must present to assume NAME-manager, unique to your installation, so no other Dosu customer's settings can reach your account. Dosu gives you this value."
  type        = string

  validation {
    condition     = length(var.external_id) <= 1224 && can(regex("^[A-Za-z0-9+=,.@:/_-]{16,}$", var.external_id))
    error_message = "external_id must be 16 to 1224 letters, digits or +=,.@:/_- characters."
  }
}

variable "dosu_access" {
  description = "Whether Dosu can assume NAME-manager. Set to false and apply to revoke Dosu's access; set back to true to restore it. Everything else stays in place either way."
  type        = bool
  default     = true
}

variable "runtime" {
  description = "Where the installation's containers run. \"ecs\": ECS on Fargate, in an account dedicated to Dosu. \"eks\": the installation's Helm chart, in your own EKS cluster (eks)."
  type        = string
  default     = "ecs"

  validation {
    condition     = contains(["ecs", "eks"], var.runtime)
    error_message = "runtime must be \"ecs\" or \"eks\"."
  }
}

variable "eks" {
  description = <<-EOT
    With runtime = "eks": your cluster, and how Dosu reaches it.
      cluster_name: the EKS cluster, in this account and region. Its
        authentication mode must allow access entries (API or
        API_AND_CONFIG_MAP), and the EKS Pod Identity Agent add-on must run.
      namespace: the installation's namespace, as dosu-k8s-bootstrap's namespace.
      manager_group: the Kubernetes group NAME-manager's access entry puts it
        in, as dosu-k8s-bootstrap's manager_group.
      pull_mode: create no access entry, so Dosu can't reach the cluster:
        your own Argo CD or Flux installs the chart, and Dosu manages only
        the cloud resources.
      oidc_provider_arn: the cluster's IAM OIDC provider. With it, the
        External Secrets Operator reads the installation's secrets as the ServiceAccount
        NAME-secrets in the installation's namespace only (IRSA). Recommended.
      external_secrets_controller_role_arn: without an OIDC provider, the
        role your External Secrets Operator's controller runs as. It may
        then assume NAME-secrets, from any SecretStore in the cluster: only
        your cluster's admins can make one elsewhere.
    Neither of the last two: no NAME-secrets role, for
    dosu-k8s-bootstrap's secrets_provider = "kubernetes", with pull_mode:
    Dosu's app stack installs the chart with External Secrets only.
      domain: the installation's domain. NAME-manager may change Route 53 records only
        for it and the names under it (the certificate's validation
        records). Null: none, so the installation's DNS is yours.
  EOT
  type = object({
    cluster_name                         = string
    namespace                            = optional(string)
    manager_group                        = optional(string)
    pull_mode                            = optional(bool, false)
    oidc_provider_arn                    = optional(string)
    external_secrets_controller_role_arn = optional(string)
    domain                               = optional(string)
  })
  default = null

  validation {
    condition     = var.eks == null || can(regex("^[0-9A-Za-z][A-Za-z0-9_-]{0,99}$", var.eks.cluster_name))
    error_message = "eks.cluster_name must be an EKS cluster name."
  }
  validation {
    condition     = var.eks == null || try(var.eks.namespace == null || can(regex("^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$", var.eks.namespace)), false)
    error_message = "eks.namespace must be a DNS label."
  }
  validation {
    condition     = var.eks == null || try(var.eks.oidc_provider_arn == null || can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:oidc-provider/.+$", var.eks.oidc_provider_arn)), false)
    error_message = "eks.oidc_provider_arn must be an IAM OIDC provider ARN, arn:aws:iam::ACCOUNT:oidc-provider/oidc.eks.REGION.amazonaws.com/id/ID."
  }
  validation {
    condition     = var.eks == null || try(var.eks.external_secrets_controller_role_arn == null || can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:role/.+$", var.eks.external_secrets_controller_role_arn)), false)
    error_message = "eks.external_secrets_controller_role_arn must be an IAM role ARN."
  }
  validation {
    condition     = var.eks == null || try(var.eks.domain == null || can(regex("^([a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?\\.)+[a-z]{2,}$", var.eks.domain)), false)
    error_message = "eks.domain must be a lowercase domain name, such as dosu.example.com."
  }
  validation {
    condition     = var.eks == null || try(var.eks.oidc_provider_arn == null || var.eks.external_secrets_controller_role_arn == null, false)
    error_message = "Set eks.oidc_provider_arn or eks.external_secrets_controller_role_arn, not both."
  }
}

variable "create_kms_key" {
  description = "Create a customer managed KMS key for Dosu (alias/NAME, rotated yearly). It encrypts the state bucket, RDS, the session bucket, the secrets and EFS. Leave false to use kms_key_arn, or neither for AWS managed keys."
  type        = bool
  default     = false
}

variable "kms_key_arn" {
  description = "Your own KMS key, in the region, as an ARN. Its key policy must let IAM policies in this account grant its use (the default key policy does): the bootstrap grants NAME-manager and the runtime roles what they need. Null for none, or with create_kms_key."
  type        = string
  default     = null

  validation {
    condition     = var.kms_key_arn == null || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/.+$", var.kms_key_arn))
    error_message = "kms_key_arn must be a KMS key ARN, arn:aws:kms:REGION:ACCOUNT:key/ID."
  }
}

variable "state_bucket_name" {
  description = "Name of the bucket for the installation's OpenTofu state. Defaults to NAME-tofu-state-ACCOUNT-REGION."
  type        = string
  default     = null
}

variable "session_bucket_name" {
  description = "Name of the bucket seshi stores sessions in. The base module creates it; the bootstrap grants seshi and seshi-worker access to this name only. Defaults to NAME-sessions-ACCOUNT-REGION."
  type        = string
  default     = null
}

variable "search_bucket_name" {
  description = "Name of the bucket seshi stores its LanceDB search index in. The base module creates it; the bootstrap grants seshi and seshi-sql read access and seshi-worker write access to this name only. Defaults to NAME-search-ACCOUNT-REGION."
  type        = string
  default     = null
}

variable "extra_secrets" {
  description = "More secrets for the installation's workloads, by the environment variable they fill, with a description. The bootstrap creates them empty, like the LLM keys, and you add their values."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for env in keys(var.extra_secrets) : can(regex("^[A-Z][A-Z0-9_]*$", env))])
    error_message = "extra_secrets keys must be environment variable names: capital letters, digits and underscores."
  }
}

variable "block_public_s3" {
  description = "Turn on S3 Block Public Access for the whole account, so no bucket or object in it can be made public. NAME-manager can't turn it off. Set to false only if your organization already sets it."
  type        = bool
  default     = true
}

variable "permissions_boundary_arn" {
  description = "A permissions boundary to attach to every role the bootstrap creates, if your organization requires one. It must allow what the roles' policies grant."
  type        = string
  default     = null
}

variable "tags" {
  description = "Tags for the resources the bootstrap creates."
  type        = map(string)
  default     = {}
}

variable "bedrock_access" {
  description = "Let the API and the worker call models on Amazon Bedrock as their own roles: Claude, OpenAI's models and the embedding models, in any region a cross-region inference profile routes to. Set it when Dosu reaches its models or embeddings on Bedrock (the app module's llm.provider = \"bedrock\"). Requesting access to each model in the Bedrock console is yours to do: it accepts the model's terms."
  type        = bool
  default     = false
}

variable "support_window_expires" {
  description = "Open a support window until this time, as an RFC 3339 timestamp such as \"2026-12-12T17:00:00Z\", at most 7 days ahead: NAME-manager may read the installation's CloudWatch log groups (support_window_log_groups) until then, and nothing else changes. Null keeps it closed. It closes by itself at that time; set it back to null and apply to close it early."
  type        = string
  default     = null

  validation {
    condition     = var.support_window_expires == null || can(timecmp(var.support_window_expires, "2000-01-01T00:00:00Z"))
    error_message = "support_window_expires must be an RFC 3339 timestamp, such as \"2026-12-12T17:00:00Z\"."
  }
}

variable "support_window_log_groups" {
  description = "The CloudWatch log groups NAME-manager may read while the support window is open, by name (a trailing * matches a prefix). Null: the installation's own on ECS (/NAME/* and its job runner's). On EKS, needed with support_window_expires: groups that hold only the installation's namespace's logs (Container Insights' /aws/containerinsights/CLUSTER/application holds every namespace's)."
  type        = list(string)
  default     = null

  validation {
    condition     = var.support_window_log_groups == null || try(length(var.support_window_log_groups) > 0 && alltrue([for g in var.support_window_log_groups : can(regex("^[A-Za-z0-9_./#-]+\\*?$", g))]), false)
    error_message = "support_window_log_groups must name at least one log group: letters, digits and _ . / # -, with an optional trailing *."
  }
}
