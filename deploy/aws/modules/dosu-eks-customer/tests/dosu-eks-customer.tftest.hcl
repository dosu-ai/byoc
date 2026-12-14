# Both bootstraps against mocked providers: no account, no cluster, nothing
# created. Each module's own tests check what it makes; these check that one
# apply wires the first's eks output into the second.
#   tofu test        (or terraform test)

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }
  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }
  mock_data "aws_region" {
    defaults = {
      region = "us-west-2"
    }
  }
  # A cluster with access entries on, whose OIDC issuer is the provider the
  # eks tests name.
  mock_data "aws_eks_cluster" {
    defaults = {
      access_config = [{ authentication_mode = "API_AND_CONFIG_MAP", bootstrap_cluster_creator_admin_permissions = false }]
      identity      = [{ oidc = [{ issuer = "https://oidc.eks.us-west-2.amazonaws.com/id/ABCDEF" }] }]
    }
  }
  # The provider checks ARNs it is given, so mocked ones must look real.
  mock_resource "aws_iam_policy" {
    defaults = {
      arn = "arn:aws:iam::123456789012:policy/adx-mock"
    }
  }
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/adx-mock"
    }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = {
      arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:adx-mock-AbCdEf"
    }
  }
  mock_resource "aws_kms_key" {
    defaults = {
      arn = "arn:aws:kms:us-west-2:123456789012:key/00000000-0000-0000-0000-000000000000"
    }
  }
}

mock_provider "kubernetes" {}

override_resource {
  target = module.k8s.kubernetes_manifest.workload_policy
  values = { object = {} }
}
override_resource {
  target = module.k8s.kubernetes_manifest.workload_binding
  values = { object = {} }
}
override_resource {
  target = module.k8s.kubernetes_manifest.secret_policy
  values = { object = {} }
}
override_resource {
  target = module.k8s.kubernetes_manifest.secret_binding
  values = { object = {} }
}
override_resource {
  target = module.k8s.kubernetes_manifest.secret_store
  values = { object = {} }
}
override_resource {
  target = module.k8s.kubernetes_manifest.external_secret_policy
  values = { object = {} }
}
override_resource {
  target = module.k8s.kubernetes_manifest.external_secret_binding
  values = { object = {} }
}
override_resource {
  target = module.k8s.kubernetes_manifest.auto_mode_ingress_class_params
  values = { object = {} }
}

variables {
  # Installations made before the rename to Dosu: the names below are adx-*.
  name              = "adx"
  region            = "us-west-2"
  dosu_role_arn     = "arn:aws:iam::999999999999:role/adx-control"
  external_id       = "adx-acme-0123456789abcdef"
  cluster_name      = "prod"
  oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.us-west-2.amazonaws.com/id/ABCDEF"
  domain            = "adx.acme.example"
  eks_auto_mode     = true
}

run "one_apply_makes_both" {
  command = apply

  assert {
    condition     = output.bootstrap.runtime == "eks" && output.bootstrap.eks.cluster_name == "prod" && !output.bootstrap.eks.pull_mode
    error_message = "The AWS side must be the EKS runtime, for the named cluster, with Dosu's access entry."
  }
  assert {
    condition     = module.k8s.namespace == output.bootstrap.eks.namespace && module.k8s.secrets.mode == "external-secrets" && module.k8s.admission_mode == "warn"
    error_message = "The cluster side must use the AWS side's namespace and External Secrets, and start by warning."
  }
  assert {
    condition     = output.bootstrap.eks.secrets_role_arn != null
    error_message = "With an OIDC provider, ESO must get the adx-secrets role (IRSA)."
  }
}

run "revokes_dosu" {
  command = apply

  variables {
    dosu_access    = false
    admission_mode = "deny"
    eks_auto_mode  = false
  }

  assert {
    condition     = module.k8s.admission_mode == "deny"
    error_message = "admission_mode must reach the cluster side."
  }
}

# A first apply plans the cluster side before the roles exist, so their ARNs
# are unknown then (as computed values are in a mocked plan).
run "plans_before_the_roles_exist" {
  command = plan
}

run "pull_mode_gives_no_cluster_access" {
  command = apply

  variables {
    pull_mode = true
  }

  assert {
    condition     = output.bootstrap.eks.pull_mode && output.bootstrap.eks.manager_group == null
    error_message = "In pull_mode, adx-manager must get no EKS access entry and no Kubernetes manager_group."
  }
}
