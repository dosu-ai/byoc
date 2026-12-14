# dosu-aws-bootstrap

You apply this module once, with your own admin credentials, in an AWS account
dedicated to your Dosu installation. It creates `dosu-manager`, a role with
narrow policies and explicit denies, and lets Dosu (the team) assume it. Dosu
then builds and upgrades the installation in the account as `dosu-manager`, and
you can take that access away at any time.

## Before you apply

- **A dedicated account.** A new member account in your AWS Organization, with
  nothing else in it. Where AWS can't scope a permission to the installation's
  resources by name (most of EC2, ECS and RDS), `dosu-manager`'s cover the
  account.
- **Who applies it.** An administrator of the account: the module creates IAM
  roles and policies, secrets, a bucket, optionally a KMS key, and turns on S3
  Block Public Access for the account (`block_public_s3`).
- **Your organization's policies.** If an SCP requires a permissions boundary
  on new roles, pass it as `permissions_boundary_arn`. If one denies regions,
  allow the installation's.
- **From Dosu:** its control-plane role (`dosu_role_arn`) and your external ID
  (`external_id`).

## Apply

```hcl
module "adx_bootstrap" {
  source = "github.com/dosu-ai/byoc//deploy/aws/modules/dosu-aws-bootstrap?ref=vX.Y.Z"

  region        = "us-west-2"
  dosu_role_arn = "arn:aws:iam::…:role/…" # from Dosu
  external_id   = "…"                     # from Dosu

  # Optional
  # create_kms_key = true                             # or
  # kms_key_arn    = "arn:aws:kms:us-west-2:…:key/…"
}

provider "aws" {
  region = "us-west-2"
}
```

Keep this configuration's state wherever you keep your own. Then send Dosu
the outputs `manager_role_arn`, `state_bucket` and `account_id`, and fill the
secrets the `provided_secrets` output lists, the LLM API keys and the secret
of the OAuth client people sign in through: `dosu-google-client-secret` for
Google, or `dosu-oidc-client-secret` for Okta, Microsoft Entra or another
OpenID Connect provider. The other stays empty.

```bash
aws secretsmanager put-secret-value --secret-id dosu-openai-api-key --secret-string "$KEY"
```

Dosu puts the license key in `dosu-license-key` itself: `dosu-manager` may write
that one secret's value, and read none (the first-admin job won't open
sign-in without a key Dosu accepts).

[docs/ecs/byoc/customer-agent.md](../../docs/ecs/byoc/customer-agent.md) is
the whole of your side as a guide for a coding agent, with a preflight
(`scripts/ecs-preflight.sh`) that checks the account before and after.
[cloudformation](../../cloudformation/README.md) has this module as a
CloudFormation template.

## On EKS

With `runtime = "eks"`, the installation runs as a Helm chart in an EKS
cluster of yours, in the same account, instead of on ECS. The account then
needn't be the installation's alone: `dosu-manager` gets no ECS, Lambda, EFS or
VPC creation, and `eks:DescribeCluster` on your cluster only (none in pull
mode). It may make security groups, RDS resources and ACM certificates only
tagged `managed-by = adx`, and change or delete only those, so not your
cluster's or another team's; it reads the rest. It may change Route 53 records
only for `eks.domain` and the names under it (the certificate's validation
records), and none without it. Its buckets, alarms and log groups are named
`dosu-*`. The module also creates:

- **An EKS access entry** for `dosu-manager`, putting it in the Kubernetes
  group `dosu:manager` with no AWS access policy. What that group may do is
  [dosu-k8s-bootstrap](../../../k8s/modules/dosu-k8s-bootstrap)'s Role, in the
  installation's namespace only. `pull_mode = true` creates none: your own
  Argo CD or Flux installs the chart, with the values Dosu's app stack outputs
  (`chart_values`), and Dosu can't reach the cluster. See the chart's
  [Installing with Argo
  CD](../../../k8s/chart/dosu/README.md#installing-with-argo-cd).
- **Pod Identity roles and associations** for the three workloads that call
  AWS (`dosu-seshi`, `dosu-seshi-worker`, `dosu-migrate`), each trusted only for
  its own ServiceAccount, namespace and cluster through the session tags EKS
  Pod Identity sets. The other workloads get no AWS identity.
- **`dosu-secrets`**, which the External Secrets Operator reads the
  installation's secrets as. ESO can't use Pod Identity for a ServiceAccount
  other than its own controller's, so either give `oidc_provider_arn` (IRSA:
  only the ServiceAccount `dosu-secrets` in the installation's namespace can
  assume it; recommended), or `external_secrets_controller_role_arn` (your
  controller's role assumes it, so any SecretStore in the cluster could name
  it: only your cluster's admins can make one outside the installation's
  namespace). With neither there is no `dosu-secrets`, for Kubernetes Secrets
  you fill: use `pull_mode` then, as Dosu's app stack installs the chart, and
  outputs its values, with External Secrets only.

```hcl
module "adx_bootstrap" {
  source = "github.com/dosu-ai/byoc//deploy/aws/modules/dosu-aws-bootstrap?ref=vX.Y.Z"

  region        = "us-east-2"
  dosu_role_arn = "arn:aws:iam::…:role/…" # from Dosu
  external_id   = "…"                     # from Dosu

  runtime = "eks"
  eks = {
    cluster_name      = "prod"
    oidc_provider_arn = "arn:aws:iam::…:oidc-provider/oidc.eks.us-east-2.amazonaws.com/id/…"
    domain            = "dosu.example.com" # the installation's DNS records; null to keep DNS yours
  }
}
```

The cluster needs access entries on (authentication mode `API` or
`API_AND_CONFIG_MAP`; the plan stops if they aren't, or if
`oidc_provider_arn` isn't the cluster's), the EKS Pod Identity Agent add-on, and nodes on EC2
(not Fargate, which has no Pod Identity). Its endpoint must let Dosu's
addresses in, or use `pull_mode`. Turn on the cluster's audit log: it records
`dosu-manager:SESSION` for each of Dosu's requests. Then apply
[dosu-k8s-bootstrap](../../../k8s/modules/dosu-k8s-bootstrap) to the cluster
with this module's `eks` output (`namespace`, `manager_group`,
`secret_store_provider`, `service_account_annotations`).
[docs/eks/RUN_THROUGH.md](../../docs/eks/RUN_THROUGH.md) goes through it end to end.

`dosu_access = false` still ends Dosu's access on EKS: no one can assume
`dosu-manager`, so its access entry admits no one.

## What Dosu gets

Dosu's role can assume `dosu-manager` with your external ID, for an hour at a
time, and no other role. There are no keys or users. As `dosu-manager`, Dosu
can manage, in the installation's region only:

- the VPC, subnets, NAT, security groups and VPC endpoints;
- the load balancer, its ACM certificate, WAF, Route 53 records and Cloud Map;
- ECS: the cluster, task definitions, services and their autoscaling, and the
  installation's job tasks; the `dosu-*` Lambda function that runs those jobs;
- RDS instances and EFS file systems;
- S3 buckets named `dosu-*` (their settings, not their contents) and the
  objects of the state bucket;
- log groups (not their contents), alarms, dashboards and the alarm topic;
- which secrets exist and whether they have a value.

It can also start ECS tasks as the roles the bootstrap creates (a task and an
execution role for each of `api`, `worker`, `seshi`, `seshi_worker`, `auth`,
`dashboard` and `migrate`), and the job runner as its own. The bootstrap also
creates a read-only `dosu-seshi-sql` role that `dosu-seshi` assumes via STS for
DuckDB SQL queries against the search bucket (`dosu-manager` cannot assume or
pass it). If you supply an external cross-account KMS key (`kms_key_arn`)
whose key policy enumerates individual role ARNs rather than delegating to the
installation's account root, also allow `dosu-seshi-worker`
(`Decrypt`/`GenerateDataKey`), `dosu-seshi-sql` (`Decrypt`), and
`dosu-seshi-worker-execution` (`Decrypt`). The full list, with the reason for
each group, is in [permissions.tf](permissions.tf).

## What Dosu does not get

On either runtime, the EKS APIs that grant access to a cluster or change one:
access entries and access policies, Pod Identity associations, identity
providers, cluster settings and versions, node groups, add-ons and Fargate
profiles (`NoClusterAccess`).

[guardrails.tf](guardrails.tf) denies these outright. A deny wins over any
allow, so they hold even if a policy above is loosened:

- reading or writing any object in any bucket other than the state bucket, so
  not the session data the session store keeps (it can list object names: S3
  checks a bucket exists with the listing permission);
- giving a bucket a policy, an ACL or an access point, making anything public,
  or replicating, inventorying or sending notifications about a bucket's
  objects;
- reading a secret's value, adding one, creating or deleting a secret, or
  giving one a resource policy. The bootstrap creates every secret, so Dosu
  can't choose a password or signing key and then know it;
- connecting to the database, the RDS Data API, exporting it, sharing its
  snapshots with another account, zero-ETL copies, or its log files;
- mounting EFS or giving it a policy;
- reading or querying logs, which can hold your data, outside a support
  window you open (below); exporting, streaming or unmasking them, ever;
- any IAM change: no roles, users, keys or policies, and no assuming other
  roles;
- administering a KMS key, or using one other than through S3, RDS and EFS;
- a shell: ECS Exec, Session Manager, EC2 Instance Connect, or launching EC2
  instances;
- VPC peering, transit gateways, VPNs, traffic mirroring, or copying disks;
- stopping or changing CloudTrail, Config or GuardDuty, or touching the
  account or your organization;
- acting in any other region.

A plan fails if `permissions.tf` allows an action `guardrails.tf` denies by
name, or a whole service such as `s3:*` or `kms:*` (main.tf). CI checks every
action against AWS's published list, and that each permission-management or
data-plane action a wildcard reaches is denied or explained
([check-actions.py](../../scripts/check-actions.py)).

## What still rests on other controls

The list above is about AWS's APIs. It is not a boundary around your data,
because `dosu-manager` deploys the installation's workloads: it sets each
task's command and environment, and starts them as the roles above. Dosu's
image has a shell and Python. So Dosu could run a task as `dosu-migrate` with a
command of its choosing and read what that role can: every secret of the
installation, and through them the database. A task as `dosu-seshi` reads the
session bucket.

Two things differ from GCP, where Binary Authorization checks the image:

- **No image check.** ECS has no equivalent, so `dosu-manager` could start any
  image. ECS records the digest each deployment runs, and CloudTrail records
  each task definition Dosu registers.
- **The database password.** `rds:ModifyDBInstance`, which resizing and
  upgrading the instance need, also sets the master password. AWS offers no
  way to allow the first and not the second, so Dosu could set a password it
  knows. CloudTrail records the call.

What protects your data from Dosu is the contract and CloudTrail, which
records every call `dosu-manager` makes, with the source identity Dosu sets for
each session. The denies keep it from reaching data through AWS's APIs
directly.

## Support window

When Dosu needs to debug, a failed install or an incident, open a support
window rather than sending it logs one by one:

```hcl
  support_window_expires = "2026-12-12T17:00:00Z" # RFC 3339, at most 7 days ahead
  # support_window_log_groups = ["/eks/prod/adx"]  # needed on EKS
```

Until that time `dosu-manager` may read and query the log groups the window
names, and no others. On ECS those are the installation's own (`/dosu/*` and
the job runner's). On EKS there is no default: name groups that hold only the
installation's namespace's logs, which your cluster ships to CloudWatch.
Container Insights' `/aws/containerinsights/CLUSTER/application` holds every
namespace's, so don't name it on a shared cluster.

The allow (`dosu-manager-support-window`) carries an `aws:CurrentTime`
condition, and so does a deny on every read once the window has closed
(`NoLogReadsAfterWindow`): at that time it closes by itself, whether or not
anyone applies, and the next plan removes the policy. Reads outside the
window's groups stay denied throughout (`NoLogReads`, by `NotResource`).
Query results are fetched by ID, which IAM can't scope, but the window doesn't
allow listing queries (`DescribeQueries`), so Dosu sees only its own. Nothing
else changes: no data, secret or access in the cluster, and live tail,
exporting, streaming and unmasking logs stay denied (`NoLogContents`). With a
permissions boundary, it must allow these reads. Set the time to null and
apply to close the window early, and `dosu_access = false` closes it with the
rest. The `support_window` output says until when it is open, and over which
groups; CloudTrail records each read.

Only you open it: Dosu can't change IAM (guardrails.tf). A first install goes
faster with a window open for it, about three days. The CloudFormation
templates (`deploy/aws/cloudformation`) don't open one: use this module for
that.

## Revoking access

Set `dosu_access = false` and apply. Dosu's role can no longer assume
`dosu-manager`; everything else stays in place, and the installation keeps
running. Sessions Dosu already holds last up to an hour: to end them at once,
use **Revoke active sessions** on the `dosu-manager` role in the IAM console.
