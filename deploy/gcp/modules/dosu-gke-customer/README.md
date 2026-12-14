# dosu-gke-customer

Everything you apply for your Dosu installation on GKE, in one apply, with
your own admin credentials on the project and cluster-admin on the cluster:

- [dosu-gcp-bootstrap](../dosu-gcp-bootstrap) with `runtime = "gke"` makes
  `dosu-manager` (the service account Dosu acts as) and lets it read the
  cluster's address. It also makes the workloads' accounts and their
  Workload Identity bindings, `dosu-secrets` for the External Secrets
  Operator, the grant that lets Dosu write the license key (and read none),
  the bucket for Dosu's state, and, by default, the project's Binary
  Authorization policy. Its README says exactly what Dosu may and may not do.
- [dosu-k8s-bootstrap](../../../k8s/modules/dosu-k8s-bootstrap) makes the
  installation's namespace and ServiceAccounts and `dosu-manager`'s Role, in
  that namespace only. It also makes the admission policies and the
  SecretStore.

The second takes the first's `gke` output, so you pass nothing between them.
To apply them separately, because the project's and the cluster's admins
are different teams, use the two modules directly: each one's README shows
how.

The cluster must exist first, in this project, with Workload Identity
Federation for GKE and the Gateway API: the plan reads it and stops, saying
what to change, if not.

```hcl
provider "google" {
  project = "acme-adx"
}
provider "google-beta" {
  project = "acme-adx"
}

# As you, with cluster-admin, through the cluster's DNS endpoint.
data "google_client_config" "this" {}
provider "kubernetes" {
  host  = "https://gke-….us-central1.gke.goog" # gcloud container clusters describe … --format 'value(controlPlaneEndpointsConfig.dnsEndpointConfig.endpoint)'
  token = data.google_client_config.this.access_token
}

module "dosu" {
  source = "github.com/dosu-ai/byoc//deploy/gcp/modules/dosu-gke-customer?ref=vX.Y.Z"

  project_id           = "acme-adx"
  region               = "us-central1"
  dosu_service_account = "…@….iam.gserviceaccount.com" # from Dosu
  binauthz_attestors   = ["projects/…/attestors/…"]     # from Dosu

  cluster_name         = "prod"
  cluster_location     = "us-central1"
  node_service_account = "…-compute@developer.gserviceaccount.com" # so the nodes can pull Dosu's image
}

output "bootstrap" {
  value = module.dosu.bootstrap
}
```

Send Dosu the `bootstrap` output (`deploy/gcp/scripts/gke-preflight.sh
after` writes it as `dosu-bootstrap.json`). It holds emails and names, no
secret values.

## From Cloud Shell

The same apply, with nothing to install, from Cloud Shell: a tutorial walks
through it, as you, with this module from the release's checkout and the
state in a bucket of yours. Open it at your release's tag:

```text
https://shell.cloud.google.com/cloudshell/editor?cloudshell_git_repo=https://github.com/dosu-ai/byoc&cloudshell_git_branch=vX.Y.Z&cloudshell_workspace=deploy/gcp/cloudshell/gke&cloudshell_tutorial=tutorial.md
```

The configuration it applies is [deploy/gcp/cloudshell/gke](../../cloudshell/gke).

## Support window

`support_window_expires = "2026-12-12T17:00:00Z"` (RFC 3339, at most 7 days
ahead) lets Dosu read the installation's containers' logs, through a log view
that holds only theirs, until then, and closes by itself at that time. Open
one when Dosu needs to debug, and for the first install. See
[dosu-gcp-bootstrap](../dosu-gcp-bootstrap/README.md#support-window).

## Pull mode

`pull_mode = true` is for clusters where your own Argo CD or Flux installs
the chart: `dosu-manager` then gets no IAM role on the cluster and the
Kubernetes bootstrap gives it no Role. Dosu still writes `ADX_LICENSE_KEY`
and runs the GCP stacks; the app stack installs nothing in the cluster and
outputs `chart_values` instead, for the Application
[the chart's README](../../../k8s/chart/dosu/README.md#installing-with-argo-cd)
shows. The Cloud Shell tutorial applies push mode only: for pull mode, use
this module as above. The GKE BYOC guides walk pull mode end to end, with
its own handoff (HP): [customer-agent.md](../../docs/gke/byoc/customer-agent.md)
step 9a and [dosu-agent.md](../../docs/gke/byoc/dosu-agent.md) step 9.

## Binary Authorization

By default the bootstrap sets the project's Binary Authorization policy to
require Dosu's attestors. That replaces the project's **whole** policy, every
cluster's rules in it, not only the installation's. It's enforced on the
cluster once you turn Binary Authorization on for it
(`--binauthz-evaluation-mode PROJECT_SINGLETON_POLICY_ENFORCE`).

If the project has a policy of its own you keep, set
`binauthz_policy = false`: the bootstrap leaves it alone and needs no
attestors. Add Dosu's attestors to your own policy for Dosu's image if you
want the check, and verify the image's cosign signature before each release
either way.

`dosu_access = false` ends Dosu's access, as in dosu-gcp-bootstrap.

## Models on Vertex AI

`vertex_ai_access = true` lets the installation's API and worker call models
on Vertex AI in this project as their own service accounts (Workload
Identity), with no model API keys, when Dosu's app stack sets
`llm.provider = "vertex"`. Enable the models in Model Garden yourself: that
accepts their terms.
