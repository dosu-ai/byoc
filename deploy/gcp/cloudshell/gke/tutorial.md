# Your side of Dosu on GKE

<walkthrough-tutorial-duration duration="15"></walkthrough-tutorial-duration>

This applies your side of your Dosu installation to your GKE cluster:
`dosu-manager` (the service account the Dosu team deploys the installation as),
the workloads' accounts, the installation's namespace, `dosu-manager`'s Role in
it and the admission policies. It runs as you, from this checkout of
`github.com/dosu-ai/byoc` at the release Dosu named in its kickoff (H1). It
creates no keys, and no secret passes through it.

You need owner on the project, cluster-admin on the cluster, and Dosu's
kickoff message (H1). The cluster must exist, with Workload Identity and the
Gateway API.

Click **Start**.

## Pick the project

<walkthrough-project-setup></walkthrough-project-setup>

```sh
gcloud config set project <walkthrough-project-id/>
```

If Cloud Shell opened this repository in a temporary environment (it does
for a repository you haven't trusted), it has no credentials of yours yet,
and its home is deleted when the session ends. Sign in, for `gcloud` and for
OpenTofu:

```sh
gcloud auth list --filter=status:ACTIVE --format='value(account)' | grep -q . || gcloud auth login --no-launch-browser
gcloud auth application-default print-access-token > /dev/null 2>&1 || gcloud auth application-default login --no-launch-browser
```

## Install OpenTofu

The modules need OpenTofu 1.8 or later. Cloud Shell doesn't have it; this
installs it for this session:

```sh
command -v tofu || (curl -fsSL https://get.opentofu.org/install-opentofu.sh -o /tmp/install-opentofu.sh \
  && sh /tmp/install-opentofu.sh --install-method standalone && rm /tmp/install-opentofu.sh)
tofu version
```

## Check the cluster

First let Dosu (and this tutorial) reach the cluster through its DNS
endpoint, which IAM gates, and point `kubectl` at it. Fill in your cluster
and its location (its region, or zone if it's zonal):

```sh
gcloud container clusters update CLUSTER --location LOCATION --enable-dns-access
gcloud container clusters get-credentials CLUSTER --location LOCATION --dns-endpoint
```

The preflight checks everything the installation needs and writes your
environment report (H2), if you haven't sent it already:

```sh
../../scripts/gke-preflight.sh before --project <walkthrough-project-id/> \
  --cluster CLUSTER --location LOCATION --domain ADX_DOMAIN --dns delegate > h2.txt
cat h2.txt
```

Fix any `FAIL` and rerun the check. Follow steps 2–4 of the GKE customer
guide to include the sign-in host or Workspace domains, the verified copy
(`--image-source`) and the push install mode in H2 before sending it.

## Fill in the settings

Copy the template, then fill `terraform.tfvars` from H1 and your H2:

```sh
cp -n terraform.tfvars.example terraform.tfvars
cloudshell edit terraform.tfvars
```


- `project_id`, `region`, `cluster_name`, `cluster_location`: your cluster.
- `dosu_service_account`: from H1.
- `image_repository`: the same regional repository and image path as H2.
- `node_service_account`: uncomment it with H2's node service account, so the
  nodes can pull Dosu's image.
- `shared_vpc_subnets`: if H2 warned that the cluster is on a Shared VPC,
  its subnets, so Dosu can use them.
- **Binary Authorization.** Leave `binauthz_policy = false` unless H1 names
  Dosu's attestors and your project has no policy of its own: setting it
  replaces the project's **whole** Binary Authorization policy, every
  cluster's rules in it.

## Keep the state in your project

Your side's OpenTofu state goes in a bucket of yours, never in Cloud
Shell's home, so it outlives this session:

```sh
gcloud storage buckets create gs://<walkthrough-project-id/>-adx-bootstrap-state \
  --location REGION --uniform-bucket-level-access --public-access-prevention
gcloud storage buckets update gs://<walkthrough-project-id/>-adx-bootstrap-state --versioning
tofu init -backend-config=bucket=<walkthrough-project-id/>-adx-bootstrap-state
```

## Apply

Read the plan before you apply it: about 80 to add, all of them `dosu-*`
accounts, bindings and Kubernetes objects, and one Binary Authorization
policy only if you set `binauthz_policy = true`.

```sh
tofu plan -out=plan.out
tofu apply plan.out
```

What Dosu may and may not do as `dosu-manager` is in dosu-gcp-bootstrap's
README: `cloudshell edit ../../modules/dosu-gcp-bootstrap/README.md`.

## Send H5

Give IAM a minute, then check the bootstrap and write H5:

```sh
../../scripts/gke-preflight.sh after --project <walkthrough-project-id/> \
  --cluster CLUSTER --location LOCATION --bootstrap-dir . > h5.txt
cat h5.txt
cloudshell download dosu-bootstrap.json
```

Send Dosu `h5.txt` and `dosu-bootstrap.json` (emails and names, no
secrets). Dosu takes it from here, and tells you when to fill your secrets
(H3).

## Done

<walkthrough-conclusion-trophy></walkthrough-conclusion-trophy>

Keep a copy of `terraform.tfvars`: a new Cloud Shell clones the file
fresh. To change a setting later, or to revoke Dosu's access
(`dosu_access = false`), open this tutorial again at the same release, put
your `terraform.tfvars` back, run the `tofu init` step, and apply.
