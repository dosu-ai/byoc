# Both of the customer's bootstraps for Dosu on EKS, in one apply:
# dosu-aws-bootstrap (dosu-manager, its access entry, the workloads' roles,
# the secrets) and dosu-k8s-bootstrap (the namespace, dosu-manager's Role, the
# admission policies, the SecretStore). The second takes the first's eks
# output, so it waits for it.

module "aws" {
  source = "../dosu-aws-bootstrap"

  name          = var.name
  region        = var.region
  dosu_role_arn = var.dosu_role_arn
  external_id   = var.external_id
  dosu_access   = var.dosu_access

  support_window_expires    = var.support_window_expires
  support_window_log_groups = var.support_window_log_groups

  runtime = "eks"
  eks = {
    cluster_name      = var.cluster_name
    oidc_provider_arn = var.oidc_provider_arn
    domain            = var.domain
    pull_mode         = var.pull_mode
  }

  create_kms_key           = var.create_kms_key
  kms_key_arn              = var.kms_key_arn
  block_public_s3          = var.block_public_s3
  permissions_boundary_arn = var.permissions_boundary_arn
  tags                     = var.tags
}

module "k8s" {
  source = "../../../k8s/modules/dosu-k8s-bootstrap"

  name                        = module.aws.eks.name
  namespace                   = module.aws.eks.namespace
  manager_group               = module.aws.eks.manager_group
  secrets_provider            = "external-secrets"
  secret_store_provider       = module.aws.eks.secret_store_provider
  service_account_annotations = module.aws.eks.service_account_annotations
  image_repository            = var.image_repository
  admission_mode              = var.admission_mode
  eks_auto_mode_ingress_class = var.eks_auto_mode
}
