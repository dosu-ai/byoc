# dosu-gcp-bootstrap

You apply this module once, with your own admin credentials, in a GCP project
dedicated to your Dosu installation. It creates `dosu-manager`, a service
account with a narrow custom role, and lets Dosu (the team) act as that
account. Dosu then builds and upgrades the installation in the project as
`dosu-manager`, and you can take that access away at any time.

## Before you apply

- **A dedicated project.** The module sets the project's Binary Authorization
  policy, replacing the whole policy and any other cluster's rules in it, and
  turns on the APIs the installation needs. Run nothing else in it. On GKE, if
  the project has a policy you keep, set `binauthz_policy = false` (below).
- **On GKE, the cluster first.** The Workload Identity bindings need the
  project's pool, which the first cluster with Workload Identity creates. The
  plan reads the cluster and stops, saying what to change, if it's missing,
  has no Workload Identity or no Gateway API.
- **Who applies it.** Owner on the project, plus:
  - `roles/orgpolicy.policyAdmin`, for two project policies:
    - one that makes Cloud Run check image signatures
      (`require_binauthz_on_cloud_run`). Set that variable to `false` only if
      a folder or the organization already enforces
      `run.allowedBinaryAuthorizationPolicies`.
    - an exemption from `run.managed.requireInvokerIam`, which your
      organization may enforce (Dosu's does). Only with
      `invoker_access = "check_off"`, the default.

    The installation's services are reached through the load balancer, which
    can't authenticate to them, and their ingress setting admits only the load
    balancer and your VPC. `invoker_access` says how they get past Cloud Run's
    invoker check: with it off (`"check_off"`, exempting the project from
    `requireInvokerIam`), or with `allUsers` allowed to invoke them
    (`"all_users"`, which domain restricted sharing must allow). The first
    exemption is the narrower: domain restricted sharing covers every resource
    in the project.
  - With a Shared VPC: the right to grant `roles/compute.networkUser` on the
    host project's subnets.
  - With your own CMEK key (`kms_key_id`): the right to grant access to it.
    Or set `create_kms_key` and the bootstrap makes one in the project.
- **Domain restricted sharing.** If your organization enforces
  `iam.allowedPolicyMemberDomains`, the binding for Dosu's account fails with
  "not in permitted organization". Allow Dosu's Cloud Identity customer ID for
  this project first. Dosu gives you the ID.
- **From Dosu:** the control-plane service account (`dosu_service_account`)
  and the image attestor (`binauthz_attestors`).

## Apply

```hcl
module "adx_bootstrap" {
  source = "github.com/dosu-ai/byoc//deploy/gcp/modules/dosu-gcp-bootstrap?ref=vX.Y.Z"

  project_id           = "acme-adx"
  region               = "us-central1"
  dosu_service_account = "…@….iam.gserviceaccount.com" # from Dosu
  binauthz_attestors   = ["projects/…/attestors/…"]     # from Dosu

  # Optional
  # shared_vpc_subnets = [{ project = "acme-net-host", region = "us-central1", name = "adx" }]
  # kms_key_id         = "projects/acme-kms/locations/us-central1/keyRings/adx/cryptoKeys/adx"
  # create_kms_key     = true # instead of kms_key_id
}

provider "google" {}
provider "google-beta" {}
```

Keep this configuration's state wherever you keep your own. Then send Dosu
the outputs `manager_service_account`, `state_bucket`, `project_id` and
`binauthz_service_agent`.

`dosu-ai/byoc` is the public mirror of what customers apply, published at
each release's tag. On Cloud Run, `deploy/gcp/cloudshell/cloudrun` there
applies this module from Cloud Shell, with a tutorial.

Dosu puts the license key in `dosu-license-key` itself, once the platform
stack has made that secret: `dosu-manager` may add versions to it and read
none (`manager_writable_secrets`). You fill the other secrets the platform
stack's `provided_secrets` output lists.

## On GKE

With `runtime = "gke"` the installation runs from its Helm chart in your GKE
cluster, which must be in this project (its Gateway makes the load balancer
here, from the address, certificate and Cloud Armor policy the base module
makes):

```hcl
  runtime = "gke"
  gke = {
    cluster_name     = "dosu"
    cluster_location = "us-central1"
    # namespace = "dosu"
    # pull_mode = true # your Argo CD or Flux installs the chart; Dosu gets no access to the cluster
    # node_service_account = "…" # the nodes' account: may read the project's Artifact Registry repositories
  }
  # binauthz_policy = false # keep the project's own Binary Authorization policy
```

The cluster needs Workload Identity Federation for GKE, the Gateway API, the
External Secrets Operator and, for a shared `/data`, the Filestore CSI
driver. What changes:

- Only the workloads that call Google's APIs have an account: `dosu-seshi`,
  `dosu-seshi-worker`, `dosu-migrate` (init, migrate and the first admin), and
  `dosu-seshi-sql`, which `dosu-seshi` acts as. Each trusts its Kubernetes
  ServiceAccount in `PROJECT.svc.id.goog[adx/…]` and nothing else. The rest
  get their secrets from the namespace and reach Cloud SQL by its private IP.
  That workload pool is the whole project's: the same namespace and
  ServiceAccount in any other cluster here would get the same accounts. Keep
  the installation's cluster the only one in the project, or let no one else
  make the namespace `dosu` in another.
- `dosu-secrets` reads the installation's secrets for the External Secrets
  Operator, through the SecretStore dosu-k8s-bootstrap makes
  (`gke.secret_store_provider`).
- `dosu-manager` gets `roles/container.clusterViewer`: the cluster's address
  and CA, and nothing inside it. What it may do in the cluster is
  dosu-k8s-bootstrap's Role, bound to its email (`gke.manager_user`). No
  `container.*` permission may enter `dosuManager` (guardrails.tf): most of
  them act on Kubernetes objects around that Role. No `actAs` either.
- Cloud Run's org policies aren't set. The Binary Authorization policy is, and
  applies to the cluster once you turn Binary Authorization on for it
  (`--binauthz-evaluation-mode PROJECT_SINGLETON_POLICY_ENFORCE`). It replaces
  the project's whole policy, every cluster's rules in it. With
  `binauthz_policy = false` the bootstrap leaves the policy alone and needs no
  attestor: keep your own (add Dosu's attestors to its rule for Dosu's image
  yourself), or none, and verify the image's cosign signature instead. Either
  way dosu-manager can't change the policy.
- With `gke.node_service_account`, the nodes' account may read the Artifact
  Registry repositories in this project, which is how the nodes pull Dosu's
  image. A mirror in another project needs its own grant. Without it, the
  nodes need `roles/artifactregistry.reader` on the base module's repository
  some other way, or their pulls fail with `failed to fetch oauth token`.

Then apply [dosu-k8s-bootstrap](../../../k8s/modules/dosu-k8s-bootstrap) to the
cluster with the `gke` output, or apply both in one with [dosu-gke-customer](../dosu-gke-customer).

## What Dosu gets

Dosu's account can mint short-lived tokens for `dosu-manager` and for no other
account. There are no keys. As `dosu-manager`, Dosu can manage:

- Cloud Run services, jobs and worker pools, and run jobs as deployed;
- Cloud SQL instances, databases and backups;
- GCS buckets (their settings, not their contents);
- Secret Manager secrets: it creates them empty, and the installation's jobs
  or you fill them, except the license key: `dosu-manager` may add versions to
  `dosu-license-key`, and to no other secret, so Dosu puts the key it issues
  there itself ([license.tf](license.tf));
- networks, subnets, Cloud Router and NAT, firewall rules, the load balancer,
  Cloud Armor, Certificate Manager and Cloud DNS;
- Artifact Registry repositories;
- alert policies, uptime checks, notification channels and log-based metrics,
  and read metrics.

It can also deploy workloads that run as the seven runtime accounts the
bootstrap creates (`dosu-api`, `dosu-worker`, `dosu-seshi`, `dosu-seshi-worker`,
`dosu-auth`, `dosu-dashboard`, `dosu-migrate`), and read and write the OpenTofu
state bucket. A dedicated `dosu-seshi-sql` account (read-only on the search
bucket only) is impersonated by `dosu-seshi` for DuckDB SQL queries and never
runs a workload. The full list, with the reason for each group, is in
[permissions.tf](permissions.tf).

## What Dosu does not get

`dosu-manager` cannot:

- read any object in any bucket other than the state bucket, so not the
  session data the session store keeps;
- connect to or log in to Cloud SQL, set a database user's password, run SQL
  through the API, or export, import or clone the database;
- read a secret's value, or add one to any secret but `dosu-license-key`: it
  can't choose a password or signing key and then know it, and it can't
  read the license key it writes;
- change the project's IAM policy, any bucket's or secret's IAM policy, or a
  service account's;
- create service accounts, keys or roles, or mint tokens for other accounts;
- change the Binary Authorization policy or any organization policy;
- turn APIs on or off;
- use Cloud KMS at all: the bootstrap creates or takes the CMEK key and
  grants it, so Dosu can't decrypt with it, destroy it or change who may;
- read logs, which can hold your data, outside a support window you open
  (below).

A plan fails if a change to the role would break any of these
([guardrails.tf](guardrails.tf)).

## What still rests on other controls

The list above is about Google Cloud's APIs. It is not a boundary around your
data, because `dosu-manager` deploys the installation's workloads: it sets each
service's and job's command and environment, and runs them as the six runtime
accounts. Binary Authorization checks the image, not the command, and Dosu's
image has a shell and Python. So Dosu could run a job as `dosu-migrate` with a
command of its choosing and read what that account can: every secret of the
installation, and through them the database. A job as `dosu-seshi` reads the
session bucket the same way.

What bounds this:

- **Binary Authorization.** Only images Dosu's attestor has signed can run,
  and the org policy this module sets makes every Cloud Run service, job and
  worker pool check. `dosu-manager` can change neither, so it can't bring in
  other software.
- **Your audit logs.** Every change `dosu-manager` makes, a job's command
  included, is in the project's Admin Activity audit log under its own name,
  which it can neither read nor turn off. Send them somewhere Dosu can't
  reach, such as an organization-level sink to your SIEM, to watch for a
  command that isn't the installation's.
- **Your organization policies.** Keep `sql.restrictPublicIp` and
  `compute.vmExternalIpAccess` enforced: without them, `dosu-manager` could
  give the database a public address.
- **Revoking access** (below) ends all of it at once.

## Support window

When Dosu needs to debug, a failed install or an incident, open a support
window rather than sending it logs one by one:

```hcl
  support_window_expires = "2026-12-12T17:00:00Z" # RFC 3339, at most 7 days ahead
```

Opening it makes a log view, `dosu-support`, on the project's `_Default` log
bucket (in `support_window_log_location`, `global` unless your organization
sets a default storage location for Cloud Logging), holding only the
installation's workloads' entries: the `dosu` namespace's containers in the
installation's cluster on GKE, the Cloud Run services, jobs and worker pools
otherwise. Until that time `dosu-manager` holds `roles/logging.viewAccessor` on
that view alone, under a condition that IAM enforces (`resource.name == …` and
`request.time < …`): at that time the grant stops working by itself, whether
or not anyone applies, and the next plan removes it and the view. No audit log
is in the view (the `_Required` bucket's Admin Activity logs, Data Access
logs), and no other workload's logs. Nothing else changes: no data, secret or
access in the cluster. Set it to null and apply to close the window early, and
`dosu_access = false` closes it with the rest. The `support_window` output
says until when it is open.

**To audit Dosu's reads**, turn on Data Access audit logs (`DATA_READ`) for
Cloud Logging in the project first: reading a view is a Data Access operation,
and Google Cloud records those only where they're on. The bootstrap doesn't
change your audit configuration.

Only you open it: Dosu can't, since `dosuManager` withholds
`logging.logEntries.*` and every IAM change (guardrails.tf). A first install
goes faster with a window open for it, about three days.

## Revoke Dosu's access

Set `dosu_access = false` and apply. That removes the one binding that lets
Dosu act as `dosu-manager`; everything else stays, and the installation keeps
running. Set it back to `true` to restore access.

Without OpenTofu:

```bash
gcloud iam service-accounts remove-iam-policy-binding \
  dosu-manager@PROJECT_ID.iam.gserviceaccount.com \
  --member=serviceAccount:DOSU_SERVICE_ACCOUNT \
  --role=roles/iam.serviceAccountTokenCreator
```

Tokens Dosu already minted stay valid until they expire, at most an hour. To
stop them at once, disable the account as well:

```bash
gcloud iam service-accounts disable dosu-manager@PROJECT_ID.iam.gserviceaccount.com
```

If you used `gcloud`, also set `dosu_access = false`, or your next apply
grants access again.

## Removing everything

Have Dosu tear down the installation first, then `tofu destroy` this module.
The state bucket is not force-deleted: empty it yourself once you no longer
need the state. GCP keeps a deleted custom role's ID reserved for up to 37
days, so applying again in the same project soon after needs
`gcloud iam roles undelete dosuManager --project=PROJECT_ID` first. APIs stay
enabled.
