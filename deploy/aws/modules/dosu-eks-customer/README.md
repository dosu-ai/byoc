# dosu-eks-customer

Everything you apply for your Dosu installation on EKS, in one apply, with
your own admin credentials and cluster-admin:

- [dosu-aws-bootstrap](../dosu-aws-bootstrap) with `runtime = "eks"` makes
  `dosu-manager` (the role Dosu assumes) and its EKS access entry. It also
  makes the workloads' Pod Identity roles, the `dosu-secrets` role for the
  External Secrets Operator (IRSA), the secrets (empty), and the bucket for
  Dosu's state. Its README says exactly what Dosu may and may not do.
- [dosu-k8s-bootstrap](../../../k8s/modules/dosu-k8s-bootstrap) makes the
  installation's namespace and ServiceAccounts and `dosu-manager`'s Role, in
  that namespace only. It also makes the admission policies, the SecretStore
  and, on EKS Auto Mode, the IngressClass `alb`.

The second takes the first's `eks` output, so you pass nothing between them.
To apply them separately, because the account's and the cluster's admins
are different teams, use the two modules directly.

```hcl
provider "aws" {
  region = "us-east-2"
}

data "aws_eks_cluster" "this" {
  name = "prod"
}

provider "kubernetes" {
  host                   = data.aws_eks_cluster.this.endpoint
  cluster_ca_certificate = base64decode(data.aws_eks_cluster.this.certificate_authority[0].data)
  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", "prod", "--region", "us-east-2"]
  }
}

module "dosu" {
  source = "github.com/dosu-ai/byoc//deploy/aws/modules/dosu-eks-customer?ref=vX.Y.Z"

  region        = "us-east-2"
  dosu_role_arn = "arn:aws:iam::…:role/…" # from Dosu
  external_id   = "…"                     # from Dosu

  cluster_name      = "prod"
  oidc_provider_arn = "arn:aws:iam::…:oidc-provider/oidc.eks.us-east-2.amazonaws.com/id/…"
  domain            = "dosu.example.com"
  eks_auto_mode     = true
}

output "bootstrap" {
  value = module.dosu.bootstrap
}
```

Send Dosu the `bootstrap` output (`deploy/aws/scripts/eks-preflight.sh after`
writes it as `dosu-bootstrap.json`). It holds ARNs and names, no secret
values. Then fill the secrets its `provided_secrets` lists.

## Support window

`support_window_expires = "2026-12-12T17:00:00Z"` (RFC 3339, at most 7 days
ahead), with `support_window_log_groups` naming CloudWatch log groups that
hold only the installation's namespace's logs, lets Dosu read those until
then, and closes by itself at that time. Open one when Dosu needs to debug,
and for the first install. See
[dosu-aws-bootstrap](../dosu-aws-bootstrap/README.md#support-window).

## Pull mode

`pull_mode = true` is for clusters where your own Argo CD or Flux installs
the chart: `dosu-manager` then gets no EKS access entry and no
`eks:DescribeCluster`, and the Kubernetes bootstrap gives it no Role. Dosu
still writes `ADX_LICENSE_KEY` and runs the AWS stacks; the app stack
installs nothing in the cluster, so you install the chart from
[dosu-ai/byoc](https://github.com/dosu-ai/byoc) as
[its README](../../../k8s/chart/dosu/README.md#installing-with-argo-cd)
shows, and make the DNS record and alarms yourself.

`block_public_s3` is off here, unlike in dosu-aws-bootstrap, since a cluster's
account is seldom the installation's alone. `dosu_access = false` ends Dosu's
access as there.
