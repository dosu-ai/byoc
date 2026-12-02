# Deploying ADX on GKE: the customer's agent

You are a coding agent working for a Dosu customer, in the customer's own
Google Cloud project, with their credentials. Together with Dosu, who works
from its own side at the same time, you are standing up ADX, Dosu's agent
experience platform, in the customer's GKE cluster. Your side is small and
stays in your hands: you create the service account Dosu deploys through,
the workloads' accounts, ADX's namespace and the cluster's guardrails, and
you fill the secrets. Dosu then deploys everything else through that
account, and can't read your data or your secrets.

This file is all you need: it doesn't assume you can see anything Dosu
uses.

## Handoffs

You and Dosu trade values at nine points, H1 to H9 (Dosu numbers them the
same way, so either side can say "H5 is sent"). At each one you either wait
for a message from Dosu, or write a message for your operator to send to
Dosu, through whatever channel they share (a shared Slack channel, email).
Each message to send is given below as a template: fill it in, and nothing
else. Don't go past a handoff you're waiting on.

| | Direction | What | Your step |
| --- | --- | --- | --- |
| H1 | Dosu → you | Kickoff: release, image digest, Dosu's service account | 1 |
| H2 | you → Dosu | Environment report | 2–3 |
| H4 | you → Dosu | Your Google OAuth client's ID | 5 |
| H5 | you → Dosu | Bootstrap done, with its outputs | 6–7 |
| H6 | Dosu → you | Name servers to delegate (only with DNS plan `delegate`) | 8 |
| H3 | Dosu → you | The secrets exist and the license key is in: fill yours (you reply "H3 done") | 9 |
| H7 | Dosu → you | Ready for the first admin | 10 |
| H8 | you → Dosu | First admin signed in | 10 |
| H9 | Dosu → you | Close-out: Dosu's checks passed | after |

They're listed in the order they happen. H3 comes late on GKE because
Dosu's platform stack makes the secrets, after your bootstrap.

Dosu may also ask, at any point, for a log it can't read itself (see [After
the deployment](#after-the-deployment)).

Keep the messages you send and receive with the working files (below): they
are the record of this deployment on your side.

## Rules

- **Secrets never pass through you or a message.** The Google client
  secret and the LLM API keys go straight from your operator's clipboard
  into Secret Manager. Prepare the command; let your operator run it in
  their own terminal, where it prompts for the value (step 9). Don't echo a
  secret, write it to a file in a repository, or put it in a `*.tfvars`
  file or a message to Dosu.
- **Never give Dosu credentials.** Dosu reaches the project only by acting
  as `adx-manager`, which its own service account may do and nothing else.
  If Dosu seems to need more access, that's a bug in the procedure: tell
  your operator and stop.
- **Don't apply the platform or app stacks.** Those are Dosu's.
- **Pin one release.** Use H1's release tag everywhere below.
- **Review every plan.** Run `tofu plan -out=…`, read what it creates, then
  apply the saved plan.

## What your operator needs

- Owner on the GCP project that holds the GKE cluster, and cluster-admin on
  the cluster. Keep the project ADX's alone if you can: the bootstrap turns
  on APIs there, and the cluster's Workload Identity pool is the whole
  project's.
- The cluster itself, made before step 6, on Kubernetes 1.35 or later, with
  Workload Identity Federation for GKE, the Gateway API, and the External
  Secrets Operator. The preflight (step 2) says what's missing and how to
  add it.
- Either a browser for Cloud Shell (step 6 offers it, with nothing to
  install), or OpenTofu 1.10 or later (or Terraform 1.11), `gcloud`,
  `kubectl` with `gke-gcloud-auth-plugin`, `helm`, `cosign` 2.x, `jq`,
  `dig` and `curl`.
- Access to the DNS for ADX's domain (unless you use a hostname of Dosu's,
  below), and to a Google Cloud project for the OAuth client people sign in
  with (step 5).
- The person who will be ADX's first admin, with a Google Workspace account
  in the Workspace that will use ADX. If you know their email now, give it
  to the preflight (step 2) and they can sign in any time in the week after
  H7. If not, they need to be available during step 10.

Keep the working files (the bootstrap's configuration, plans, the
messages) in one folder outside any repository, `$W` below, or wherever the
customer keeps its infrastructure code. The bootstrap's state goes in a
bucket of yours (step 6).

## 1. Read the kickoff

H1, from Dosu: the release tag, where to get the preflight script, the image
digest and how to verify its signature, Dosu's control-plane service account
(`dosu_service_account`), and, if your organization enforces domain
restricted sharing, Dosu's Cloud Identity customer ID. If any is missing,
ask for it before you go on.

The image is private, in Dosu's Artifact Registry repository,
`us-docker.pkg.dev/dosu-artifacts/dosu-adx/dosu-adx`. Your nodes don't pull from it: you copy each release, with
its signature, into a repository of yours (step 4), as a Google account,
group or service account of yours that Dosu lets read it for as long as your
license runs. Tell Dosu which principal when you reply to H1, if your
operator hasn't already, and wait for Dosu to confirm it before step 4.

## 2. Run the preflight

One script checks everything the cluster and project need, then prints H2,
the environment report, ready to send. Get it at H1's tag (H1 says where),
read it, and run it as the project's owner with cluster-admin in your
current kubectl context. It changes nothing except a throwaway pod in
`default`, which it deletes:

```bash
chmod +x gke-preflight.sh
./gke-preflight.sh before --project PROJECT_ID --cluster CLUSTER_NAME --location LOCATION \
  --domain ADX_DOMAIN \
  --dns delegate \
  --workspace-domains example.com \
  --alert-emails sre@example.com \
  --first-admin-email ana@example.com \
  > h2.txt
```

- `--location`: the cluster's region, or its zone if it's zonal.
- `--dns`: `zone:ZONE_NAME` if a Cloud DNS managed zone in this project
  already holds ADX's domain or its parent (Dosu then writes ADX's records
  there), or `delegate` if Dosu should create a zone for ADX's domain and
  you'll delegate to it from the parent domain's DNS (step 8), or `dosu` to
  use the hostname of Dosu's that H1 offers (such as `acme.adx.dosu.dev`) as
  `--domain`: Dosu creates its zone in your project and delegates to it
  from Dosu's own DNS, so you touch no DNS at all. Pick `dosu` if you don't
  want to change your DNS now; moving ADX to a domain of yours later means a
  new Google redirect URI and a certificate, which Dosu does in an upgrade.
- `--first-admin-email`: optional. The person who will be ADX's first
  admin, if you know who it is now. The first sign-in then opens to that
  email alone, for seven days after the install, so no one needs to run a
  job. Leave it out to choose on the day (step 10). It must be in one of
  the `--workspace-domains`.
- `--image-source REGISTRY/dosu-adx`: your copy of the image (step 4),
  which your nodes pull from.
- `--dosu-cidrs CIDRS` only if you keep the cluster's IP endpoint behind
  authorized networks instead of turning on its DNS endpoint (step 3): ask
  Dosu for them.
- `--check-namespace NS` if `default` doesn't allow pods.

Each check prints `ok`, `warn` or `FAIL`; a failure prints the command that
fixes it. Fix them and run it again until it ends without `FAIL` (step 3 says
what each check is for). Read the warnings too, Binary Authorization's
above all. Then give `h2.txt` to your operator to send to Dosu. It holds
IDs, names and emails only.

## 3. What the preflight checks

| Requirement | Why |
| --- | --- |
| Kubernetes 1.35 or later | What Dosu has proven. |
| Workload Identity Federation for GKE, with the pool `PROJECT_ID.svc.id.goog` | The workloads that call Google's APIs act as their own service accounts through it. |
| Every node pool on GKE's metadata server (`GKE_METADATA`) | Without it a pod gets the node's account, not its own. |
| The Gateway API (`--gateway-api standard`) | ADX's load balancer is a GKE Gateway. |
| The External Secrets Operator | It copies ADX's secrets from Secret Manager into the cluster. |
| A node with 4 vCPU or more free enough for 3 (or an autoscaler that adds one) | seshi-worker requests 3 vCPU and 8 GiB, and GKE's own DaemonSets take about half a vCPU, so a 4-vCPU node may not fit it: 8 vCPU is safe. |
| The control plane reachable by Dosu: its DNS endpoint open to outside traffic | IAM checks each request there, so Dosu needs no authorized network. With the IP endpoint, its authorized networks must admit Dosu's CIDRs. |
| The nodes' service account (reported) | It must pull ADX's image: the bootstrap's `node_service_account` (step 6). |
| The Filestore CSI driver (a warning) | A shared `/data` for the API and worker. Without it each pod gets its own. |
| Private services access on the cluster's VPC (reported) | Cloud SQL's private IP joins the VPC through it. Dosu makes it if there's none. |
| The only cluster in the project (a warning) | The Workload Identity pool is the project's: the same namespace and ServiceAccount in another cluster here would get ADX's accounts. |
| The project's Binary Authorization policy (a warning if it's your own) | Step 6 explains. |
| Domain restricted sharing (a warning) | The binding for Dosu's account fails unless Dosu's Cloud Identity customer ID is allowed. |
| The zone holds the domain (`--dns zone:…`) | Dosu validates the certificate and points the domain there. |
| Outbound HTTPS from pods | See below. |

ADX's pods need outbound HTTPS to these, and the script checks the first
seven from a throwaway pod. Give the list to whoever runs your firewall or
proxy:

- `telemetry.dosu.dev`: Dosu's license check and heartbeats. The first-admin
  job won't open sign-in without an answer from it.
- `api.openai.com` and `api.anthropic.com` (or the base URLs you'll use
  instead).
- Google sign-in: `accounts.google.com`, `oauth2.googleapis.com`,
  `www.googleapis.com`.
- Google's APIs: Secret Manager, Cloud Storage and the Cloud SQL Admin API
  (`*.googleapis.com`, through Cloud NAT or Private Google Access).
- The image registry: your copy's, in this project, through Private Google
  Access. Only step 4, wherever you run it, reaches Dosu's
  (`us-docker.pkg.dev`).

## 4. Verify the image's signature

Every release image is multi-arch (amd64 and arm64) and signed with cosign
by dosu-adx's release workflow; the signature travels with the image. Check
the digest from H1 before anything runs it, as the principal Dosu granted:

```bash
IMAGE=us-docker.pkg.dev/dosu-artifacts/dosu-adx/dosu-adx   # H1
gcloud auth print-access-token | cosign login us-docker.pkg.dev -u oauth2accesstoken --password-stdin
cosign verify $IMAGE@sha256:DIGEST \
  --certificate-identity https://github.com/dosu-ai/dosu-adx/.github/workflows/release.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com > /dev/null && echo verified
```

The identity and issuer are in H1 and in the release's notes on GitHub. A
failure means don't deploy: tell Dosu.

Your nodes pull from a copy in this project. Copy the image and its
signature into an Artifact Registry repository named `adx-…` (so the nodes'
grant in step 6 covers it), then verify the copy. The cluster's admission
policies admit ADX's pods only from that repository, and only by digest.

```bash
REG=REGION-docker.pkg.dev/PROJECT_ID/adx-mirror
gcloud artifacts repositories create adx-mirror --repository-format docker --location REGION
gcloud auth print-access-token | cosign login REGION-docker.pkg.dev -u oauth2accesstoken --password-stdin
cosign copy $IMAGE@sha256:DIGEST $REG/dosu-adx
cosign verify $REG/dosu-adx@sha256:DIGEST --certificate-identity … --certificate-oidc-issuer …
```

The digest stays the same. Repeat this for each release before Dosu
upgrades to it.

## 5. The Google OAuth client

People sign in to ADX with Google Workspace accounts, through an OAuth
client you own, so sign-in stays under your control.

In a Google Cloud project you own: Google Auth Platform → Audience: user
type **Internal** (only your Workspace can use it). Then Clients → Create
client:

- Application type: **Web application**, name `ADX`.
- Authorized redirect URI: `https://ADX_DOMAIN/auth/v1/callback`, exactly.

Send Dosu the client ID (it isn't secret). Google shows the client secret
on that page: your operator keeps it for step 9 and nowhere else.

```text
H4: Google OAuth client for ADX

Client ID: ….apps.googleusercontent.com
Google Cloud project:
Authorized redirect URI: https://ADX_DOMAIN/auth/v1/callback
```

## 6. Apply the bootstrap

One module, `adx-gke-customer`, makes everything on your side in one apply.
In Google Cloud:

- `adx-manager`, the service account Dosu acts as, with a narrow custom
  role and no `container.*` permission, plus `roles/container.clusterViewer`
  (the cluster's address, nothing inside it);
- the accounts of the four workloads that call Google's APIs, each trusting
  only its own Kubernetes ServiceAccount through Workload Identity, and
  `adx-secrets`, which the External Secrets Operator reads secrets as;
- a grant that lets `adx-manager` add a version to one secret,
  `adx-license-key`, and read none, so Dosu writes the license key itself;
- with `node_service_account`, read access for your nodes to ADX's image
  repositories (`adx-*`) and nothing else in Artifact Registry;
- the bucket for Dosu's OpenTofu state;
- with `binauthz_policy = true`, the project's Binary Authorization policy
  (below).

In the cluster:

- ADX's namespace and ServiceAccounts;
- `adx-manager`'s Role, in the `adx` namespace only, with no access to
  Secrets, exec, logs or anything cluster-scoped;
- the admission policies that hold every ADX pod to its own identity,
  command and image;
- the SecretStore.

The plan reads the cluster first and stops, with the command that fixes
it, if the cluster is missing or lacks Workload Identity or the Gateway API.

adx-gcp-bootstrap's README
(`https://github.com/dosu-ai/byoc/blob/vX.Y.Z/deploy/gcp/modules/adx-gcp-bootstrap/README.md`,
at H1's tag) lists exactly what Dosu may and may not do. Give it to whoever
reviews the change.

**Binary Authorization.** Setting the policy (`binauthz_policy = true`)
replaces the project's **whole** Binary Authorization policy, every
cluster's rules in it, not only ADX's. Leave it `false`, the setting below,
unless H1 names Dosu's attestors for your image and the project has no
policy of its own (the preflight's warning says if it has). With it off,
ADX's admission policies still admit only ADX's image, by digest, and you
verified that digest's signature in step 4.

Then apply it one of two ways.

**From Cloud Shell**, with nothing to install: open this link, with H1's tag
in place of `vX.Y.Z`, and follow the tutorial it opens. It signs you in,
installs OpenTofu, keeps the state in a bucket of yours, applies the module
below, and ends by writing H5 (step 7):

```text
https://shell.cloud.google.com/cloudshell/editor?cloudshell_git_repo=https://github.com/dosu-ai/byoc&cloudshell_git_branch=vX.Y.Z&cloudshell_workspace=deploy/gcp/cloudshell/gke&cloudshell_tutorial=tutorial.md
```

**From your own machine**, `$W/bootstrap/main.tf`:

```hcl
terraform {
  required_version = ">= 1.10"
  required_providers {
    google      = { source = "hashicorp/google", version = ">= 6.0" }
    google-beta = { source = "hashicorp/google-beta", version = ">= 6.0" }
    kubernetes  = { source = "hashicorp/kubernetes", version = ">= 2.36" }
  }
  # backend: wherever you keep your own state, such as a gcs bucket
}

provider "google" {
  project = "PROJECT_ID"
}
provider "google-beta" {
  project = "PROJECT_ID"
}

# As you, with cluster-admin, through the cluster's DNS endpoint.
data "google_client_config" "this" {}
data "google_container_cluster" "this" {
  name     = "CLUSTER_NAME"
  location = "LOCATION"
}
provider "kubernetes" {
  host  = "https://${data.google_container_cluster.this.control_plane_endpoints_config[0].dns_endpoint_config[0].endpoint}"
  token = data.google_client_config.this.access_token
}

module "adx" {
  source = "github.com/dosu-ai/byoc//deploy/gcp/modules/adx-gke-customer?ref=vX.Y.Z" # H1's tag

  project_id           = "PROJECT_ID"
  region               = "REGION"
  dosu_service_account = "…" # H1

  cluster_name         = "CLUSTER_NAME"
  cluster_location     = "LOCATION"
  node_service_account = "…" # H2's node service account

  binauthz_policy = false
  # binauthz_policy    = true
  # binauthz_attestors = ["projects/…/attestors/…"] # H1, if it names them

  image_repository = "REGION-docker.pkg.dev/PROJECT_ID/adx-mirror/dosu-adx" # your copy (step 4)

  # Optional:
  # admission_mode   = "deny"   # after a clean upgrade; starts at "warn"
  # create_kms_key   = true     # a CMEK key for ADX's data
}

output "bootstrap" {
  value = module.adx.bootstrap
}
```

This reaches the cluster through its DNS endpoint. If that's off, turn it
on (`gcloud container clusters update CLUSTER_NAME --location LOCATION
--enable-dns-access`) or point `host` at an endpoint your machine can
reach, with its CA.

```bash
cd $W/bootstrap
tofu init
tofu plan -out=plan.out     # about 80 to add
tofu apply plan.out         # a minute or two
```

If the project's admins and the cluster's are different teams, apply the
two halves separately instead: `adx-gcp-bootstrap` with `runtime = "gke"`,
then `adx-k8s-bootstrap` with the first one's `gke` output. Each module's
README at H1's tag shows how.

## 7. Check it, and send H5

```bash
kubectl get secretstore -n adx adx     # STATUS Valid: ESO can act as adx-secrets
```

`InvalidProviderConfig` for a minute after the apply is IAM catching up.

Then run the preflight again, after the bootstrap (the Cloud Shell tutorial
does this for you). It checks:

- that the SecretStore is `Valid`;
- that the four ServiceAccounts carry their Workload Identity annotation.

It also writes `adx-bootstrap.json`, the bootstrap's outputs (emails and
names only, no secret values), and prints H5:

```bash
./gke-preflight.sh after --project PROJECT_ID --cluster CLUSTER_NAME --location LOCATION \
  --bootstrap-dir $W/bootstrap > h5.txt
```

Add one line to `h5.txt` for step 4, `Image signature: verified for
sha256:…` and `Copied to REGISTRY/dosu-adx@sha256:…`,
then give your operator `h5.txt` and `adx-bootstrap.json` to send.

Dosu takes it from here. Your next step is step 8 if H6 arrives, otherwise
step 9 when H3 arrives.

## 8. Delegate the domain (only with DNS plan `delegate`)

With `zone:…` or `dosu`, skip this step: there's nothing for you to do.

H6 gives four Cloud DNS name servers (`ns-cloud-…googledomains.com`). At
the DNS provider for the parent domain, add four `NS` records named for
ADX's subdomain (for `adx.example.com` under `example.com`, the name
`adx`), one per name server. Then:

```bash
dig +short NS ADX_DOMAIN @1.1.1.1     # the four name servers
```

Then tell Dosu: "H6 done: the four name servers answer at 1.1.1.1." Dosu
can't finish the certificate until this answers.

## 9. Fill your secrets (after H3)

H3 says Dosu's platform stack has made ADX's secrets, empty, and that the
license key is already in `adx-license-key` (Dosu may add a version to that
one secret, and read none). Three secrets only you can fill: your OpenAI
and Anthropic keys, and the Google client secret (step 5). Have your
operator run this in their own terminal: it prompts for each value and
keeps it out of shell history, your transcript and any file.

```bash
put() { printf '%s: ' "$1"; read -rs v; echo
        printf %s "$v" | gcloud secrets versions add "$1" --project PROJECT_ID --data-file=- > /dev/null && echo "  set"
        unset v; }
put adx-openai-api-key
put adx-anthropic-api-key
put adx-google-client-secret
```

`adx-openai-embedding-api-key` stays empty unless Dosu asks for a separate
embedding key.

Then check them, and the license key, without reading any value. The
preflight prints your reply to H3:

```bash
./gke-preflight.sh secrets --project PROJECT_ID --cluster CLUSTER_NAME --location LOCATION > h3-done.txt
```

Give your operator `h3-done.txt` to send. Dosu installs ADX next, and sends
H7 when it's up.

## 10. Make the first admin

H7 says which of the two applies.

**If you named the first admin in H2**, there is nothing to run. Within
seven days of H7, that person opens `https://ADX_DOMAIN/auth/sign-in` and
signs in with that email. No one else can sign in until they have. After
seven days, run the job below instead.

**If you didn't**, when H7 arrives (the URL, and this same command), with
the person who will be the first admin at hand:

```bash
kubectl -n adx create job --from=cronjob/adx-first-admin adx-first-admin-$(date +%s)
kubectl -n adx logs -f job/adx-first-admin-…     # the name the last command printed
```

The log should say `licensed to <customer>` and then that for ten minutes
the next Google Workspace account to sign in at `/auth/sign-in` is the first
admin. Within those ten minutes, the person opens
`https://ADX_DOMAIN/auth/sign-in` in a browser and signs in, and must finish
within five minutes of opening it (Google's sign-in state expires then). Use
a Workspace account, not `@gmail.com`: its Workspace becomes the
organization, and everyone else in it joins as a member.

They should land on the dashboard's Overview. Send H8:

```text
H8: first admin signed in

First-admin job finished at: (or "named in H2")
Its log's "licensed to …" line: (or "named in H2")
Admin's email:
Organization shown in the dashboard:
```

H9, from Dosu, closes the deployment: Dosu's own checks passed.

## After the deployment

- **Logs, when Dosu asks.** `adx-manager` can't read pod logs or Cloud
  Logging, by design. If Dosu asks for a job's or pod's log (`kubectl -n
  adx logs job/adx-init`, say), read it first, then share what's relevant,
  never a secret.
- **Watch the audit logs** for `adx-manager@PROJECT_ID.iam.gserviceaccount.com`:
  the project's Admin Activity audit log records every change it makes, and
  GKE's records its requests to the cluster. Send them somewhere Dosu can't
  reach, such as an organization-level sink.
- **Admission warnings.** `kubectl get events -n adx | grep -i admission`.
  After the first upgrade with none, set `admission_mode = "deny"` and
  apply your bootstrap again.
- **Each release**: step 4 for the new digest, before Dosu upgrades.
- **Revoking Dosu's access:** `dosu_access = false`, apply, and, to end
  tokens already minted (an hour at most), `gcloud iam service-accounts
  disable adx-manager@PROJECT_ID.iam.gserviceaccount.com`. ADX keeps
  running. Enable it again before you restore access.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| The plan stops at `data.google_container_cluster.this`: "must exist … with Workload Identity" or "needs the Gateway API" | The cluster is missing, in another project, or lacks the feature: run the command the message gives, then plan again. |
| `Permission 'iam.serviceAccounts.setIamPolicy' denied … (or it may not exist)` | The project's Workload Identity pool doesn't exist yet: the cluster with Workload Identity must come first. |
| `not in permitted organization` on Dosu's binding | Domain restricted sharing: allow Dosu's Cloud Identity customer ID (H1) for this project. |
| `kubectl get secretstore` isn't `Valid` after a few minutes | ESO can't act as `adx-secrets`: `kubectl describe secretstore -n adx adx`. Check ESO's ServiceAccount `adx-secrets` carries the annotation and the node pools use `GKE_METADATA`. |
| `violates PodSecurity "restricted:latest"` | You ran a check pod in `adx`. Run it in another namespace. |
| Pods stay in `ImagePullBackOff` with `failed to fetch oauth token` | The nodes' account can't read ADX's repository: set `node_service_account` (H2) and apply again. |
| The first-admin job fails with `ADX_LICENSE_KEY is empty` | ESO hasn't synced the key Dosu wrote (H3): `kubectl get externalsecret -n adx`. Ask Dosu. |
| `could not reach https://telemetry.dosu.dev/v1/license` | Step 3: the pods have no way out to it. |
| `Dosu does not recognize ADX_LICENSE_KEY, or it was revoked` | Ask Dosu to check the license and write the key again. |
| `/auth/sign-in` says only the first admin this installation names can sign in first | Someone other than the email named in H2 tried. The named person signs in first, then everyone in the Workspace can. To name someone else, ask Dosu to change it, or wait out the seven days and run the job. |
| `the organization exists already, so nothing opened` | The first admin already signed in. Admins sign in as usual. |
| `400: OAuth callback with invalid state: token is expired` | More than five minutes between opening `/auth/sign-in` and finishing Google's sign-in. Start again; if ten minutes have passed since the job, run it again first. |
| "This Google account can't sign in here." | The account isn't in the organization's Workspace (or is `@gmail.com`). |
| The login page says sign-in isn't set up yet | No first admin yet: step 10. |
| `ERR_NAME_NOT_RESOLVED` though `dig @1.1.1.1` answers | Your machine cached the name before the record existed (up to 15 minutes). macOS: `sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder`; Chrome: clear `chrome://net-internals/#dns`. |
| `kubectl` times out (`dial tcp …:443: i/o timeout`) | The IP endpoint's authorized networks don't admit you: use the DNS endpoint (`--enable-dns-access`, then `gcloud container clusters get-credentials … --dns-endpoint`). |
| `gcloud container clusters get-credentials` changed your other contexts | It writes `~/.kube/config` unless `KUBECONFIG` is set: set it to a file of this cluster's own first. |
