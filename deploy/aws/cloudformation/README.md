# dosu-aws-bootstrap as CloudFormation

Your side of your Dosu installation in AWS, as a CloudFormation stack, for
accounts where AWS changes go through CloudFormation. Each template is
[dosu-aws-bootstrap](../modules/dosu-aws-bootstrap) for one runtime:

- [dosu-ecs-bootstrap.yaml](dosu-ecs-bootstrap.yaml), `runtime = "ecs"`, in an
  account dedicated to the installation: `dosu-manager`, with the same policies
  and denies; each workload's task and execution roles; the job runner's role;
  the empty secrets; Dosu's state bucket.
- [dosu-eks-bootstrap.yaml](dosu-eks-bootstrap.yaml), `runtime = "eks"`, for
  your EKS cluster: `dosu-manager`, with the same policies and denies; its
  EKS access entry; the workloads' Pod Identity roles and associations;
  `dosu-secrets` (IRSA); the empty secrets; Dosu's state bucket.

[generate.py](generate.py) writes both from the module itself. CI
generates them again on every change and fails if either differs, so they
grant exactly what the module does. Don't edit them by hand.

To revoke Dosu's access, deploy again with `DosuAccess=false`; the
installation keeps running. `PermissionsBoundaryArn` adds a boundary to every
role. The secrets and the state bucket stay when the stack is deleted, as the
module keeps them.

## On ECS

The template is over the 51,200 bytes CloudFormation takes inline, so it
goes through an S3 bucket of yours, any you can write to (the console does
this on its own when you upload the file):

```bash
aws cloudformation deploy --stack-name dosu-bootstrap \
  --template-file dosu-ecs-bootstrap.yaml \
  --s3-bucket A_BUCKET_OF_YOURS \
  --capabilities CAPABILITY_NAMED_IAM \
  --parameter-overrides \
    DosuRoleArn=arn:aws:iam::…:role/… \
    ExternalId=…
```

Then `ecs-preflight.sh after --bootstrap-stack dosu-bootstrap` writes
`dosu-bootstrap.json`, the file Dosu reads, from the stack's outputs.

## On EKS

```bash
aws cloudformation deploy --stack-name dosu-bootstrap \
  --template-file dosu-eks-bootstrap.yaml \
  --capabilities CAPABILITY_NAMED_IAM \
  --parameter-overrides \
    DosuRoleArn=arn:aws:iam::…:role/… \
    ExternalId=… \
    ClusterName=prod \
    OidcProviderArn=arn:aws:iam::…:oidc-provider/oidc.eks.REGION.amazonaws.com/id/… \
    Domain=dosu.example.com
```

The cluster half, dosu-k8s-bootstrap, is below.

## Not covered

- **A customer managed KMS key** (`create_kms_key`, `kms_key_arn`). The
  templates use AWS managed keys. For your own key, apply the module.
- **Account-wide S3 Block Public Access** (`block_public_s3`, on by default
  on ECS). CloudFormation has no resource for it. Turn it on in the S3
  console, or with `aws s3control put-public-access-block`;
  `ecs-preflight.sh after` warns while it's off.
- **The plan-time checks** on the cluster's authentication mode and OIDC
  provider (EKS). `eks-preflight.sh before` checks the same things, before
  you deploy.
- **The cluster half (EKS).** Kubernetes objects have no CloudFormation form, so
  apply [dosu-k8s-bootstrap](../../k8s/modules/dosu-k8s-bootstrap) with
  OpenTofu. It reads this stack's outputs:

```hcl
data "aws_cloudformation_stack" "dosu" {
  name = "dosu-bootstrap"
}

locals {
  eks = jsondecode(data.aws_cloudformation_stack.dosu.outputs["BootstrapEks"])
}

module "adx_k8s_bootstrap" {
  source = "github.com/dosu-ai/byoc//deploy/k8s/modules/dosu-k8s-bootstrap?ref=vX.Y.Z"

  name                        = try(local.eks.name, "adx") # a stack from before the rename has no name
  namespace                   = local.eks.namespace
  manager_group               = local.eks.manager_group
  secrets_provider            = "external-secrets"
  secret_store_provider       = local.eks.secret_store_provider
  service_account_annotations = local.eks.service_account_annotations
  eks_auto_mode_ingress_class = true # EKS Auto Mode only
}
```

Each `Bootstrap*` output is one of the module's outputs, as JSON, and is
named in its description. `ecs-preflight.sh after --bootstrap-stack
dosu-bootstrap` (or `eks-preflight.sh`) puts them together as
`dosu-bootstrap.json`, the file Dosu reads.
