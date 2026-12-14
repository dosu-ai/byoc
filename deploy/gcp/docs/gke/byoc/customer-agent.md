# Deploying Dosu on GKE: the customer's agent

You are a coding agent working for a Dosu customer, in the customer's own
Google Cloud project, with their credentials. Together with the Dosu team, who
work from their own side at the same time, you are standing up the customer's
Dosu installation in their GKE cluster. Below, "Dosu" alone means the Dosu
team, and "the installation" means what you deploy. Your side is small and
stays in your hands: you create the service account Dosu deploys through, the
workloads' accounts, the installation's namespace and the cluster's
guardrails, and you fill the secrets. Dosu then deploys everything else
through that account, and can't read your data or your secrets.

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
| H4 | you → Dosu | Your sign-in OAuth client: the identity provider and the client's ID | 5 |
| H5 | you → Dosu | Bootstrap done, with its outputs | 6–7 |
| H6 | Dosu → you | Name servers to delegate (only with DNS plan `delegate`) | 8 |
| H3 | Dosu → you | The secrets exist and the license key is in: fill yours (you reply "H3 done") | 9 |
| HP | Dosu → you | Pull mode only: the release and its chart values, for your Argo CD (you reply "HP done" once it synced) | 9a |
| H7 | Dosu → you | Ready for the first admin | 10 |
| H8 | you → Dosu | First admin signed in | 10 |
| H9 | Dosu → you | Close-out: Dosu's checks passed | after |

They're listed in the order they happen. H3 comes late on GKE because
Dosu's platform stack makes the secrets, after your bootstrap.

## Push mode or pull mode

Choose before step 6, and say which in H2.

- **Push mode** (the default): Dosu installs and upgrades the installation's
  Helm chart as `dosu-manager`, through the cluster's DNS endpoint. You run
  nothing in the cluster after the bootstrap.
- **Pull mode**: your own Argo CD installs the chart from Dosu's public
  mirror, `github.com/dosu-ai/byoc`, at the release's tag, with values Dosu
  sends you (HP) and you commit to your GitOps repository. `dosu-manager` gets
  no role on the cluster, so Dosu never reaches it, and each upgrade lands
  when you commit it. Pick it when Dosu mustn't reach the control plane (a
  private endpoint) or every change to the cluster goes through Git. Argo CD
  must run in the cluster, reach `github.com`, and sync from your repository.
  Keep `binauthz_policy = false` (step 6) in pull mode: a policy that admits
  only Dosu's image refuses Argo CD's own pods. Pull mode can't use the Cloud
  Shell tutorial in step 6, which applies push mode only: apply the bootstrap
  from your own machine. These steps are written for Argo CD; with Flux, a
  HelmRelease from the same chart and values works, but you'd adapt step 9a
  yourself.

Steps differ in three places: step 6 sets `pull_mode = true`, step 9a
installs the chart, and each release (After the deployment) is a commit.

Dosu may also ask, at any point, for a log it can't read itself (see [After
the deployment](#after-the-deployment)).

Keep the messages you send and receive with the working files (below): they
are the record of this deployment on your side.

## Rules

- **Secrets never pass through you or a message.** The sign-in client's
  secret and any deployment-managed model keys go straight from your operator's clipboard
  into Secret Manager. Prepare the command; let your operator run it in
  their own terminal, where it prompts for the value (step 9). Don't echo a
  secret, write it to a file in a repository, or put it in a `*.tfvars`
  file or a message to Dosu.
- **Never give Dosu credentials.** Dosu reaches the project only by acting
  as `dosu-manager`, which its own service account may do and nothing else.
  If Dosu seems to need more access, that's a bug in the procedure: tell
  your operator and stop.
- **Don't apply the platform or app stacks.** Those are Dosu's.
- **Pin one release.** Use H1's release tag everywhere below.
- **Review every plan.** Run `tofu plan -out=…`, read what it creates, then
  apply the saved plan.

## What your operator needs

- Owner on the GCP project that holds the GKE cluster, and cluster-admin on
  the cluster. Keep the project the installation's alone if you can: the
  bootstrap turns on APIs there, and the cluster's Workload Identity pool is
  the whole project's.
- The cluster itself, made before step 6, on Kubernetes 1.35 or later, with
  Workload Identity Federation for GKE, the Gateway API, and the External
  Secrets Operator. The preflight (step 2) says what's missing and how to
  add it.
- Either a browser for Cloud Shell (step 6 offers it, with nothing to
  install), or OpenTofu 1.10 or later (or Terraform 1.11), `gcloud`,
  `kubectl` with `gke-gcloud-auth-plugin`, `helm`, `cosign` 3.x, `oras`, `jq`,
  `dig` and `curl`.
- Access to the DNS for the installation's domain (unless you use a hostname
  of Dosu's, below), and to the identity provider people will sign in through,
  for its OAuth client (step 5): a Google Cloud project for Google Workspace,
  or the admin console of your Okta organization, Microsoft Entra tenant or
  other OpenID Connect provider.
- The person who will be the installation's first admin, with an account at
  that identity provider (with Google, a Google Workspace account in the
  Workspace that will use Dosu). If you know their email now, give it to the
  preflight (step 2) and they can sign in any time in the week after H7. If
  not, they need to be available during step 10.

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
echo "Install mode: push" >> h2.txt     # or: pull
```

- `--location`: the cluster's region, or its zone if it's zonal.
- `--dns`: `zone:ZONE_NAME` if a Cloud DNS managed zone in this project
  already holds the installation's domain or its parent (Dosu then writes the
  installation's records there), or `delegate` if Dosu should create a zone
  for the installation's domain and you'll delegate to it from the parent
  domain's DNS (step 8), or `dosu` to use the hostname of Dosu's that H1
  offers (such as `acme.adx.dosu.dev`) as `--domain`: Dosu creates its zone in
  your project and delegates to it from Dosu's own DNS, so you touch no DNS at
  all. Pick `dosu` if you don't want to change your DNS now; moving the
  installation to a domain of yours later means a new redirect URI at your
  identity provider and a certificate, which Dosu does in an upgrade.
- `--first-admin-email`: optional. The person who will be the installation's
  first admin, if you know who it is now. The first sign-in then opens to that
  email alone, for seven days after the install, so no one needs to run a job.
  Leave it out to choose on the day (step 10). With Google Workspace it must
  be in one of the `--workspace-domains`, your Workspace's domains; with
  another provider, leave `--workspace-domains` out.
- `--sign-in-host HOST`: only when people sign in through Okta, Microsoft
  Entra or another OpenID Connect provider (step 5). Its host: your Okta
  domain, `login.microsoftonline.com` for Microsoft Entra, or the host of
  another provider's issuer. The way-out check (step 3) then tries it in
  place of Google's sign-in.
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
| The Gateway API (`--gateway-api standard`) | The installation's load balancer is a GKE Gateway. |
| The External Secrets Operator | It copies the installation's secrets from Secret Manager into the cluster. |
| A node with 4 vCPU or more free enough for 3 (or an autoscaler that adds one) | `seshi-worker`, the session store's worker, requests 3 vCPU and 8 GiB, and GKE's own DaemonSets take about half a vCPU, so a 4-vCPU node may not fit it: 8 vCPU is safe. |
| About 9.5 vCPU and 21 GiB free across the nodes (or an autoscaler) | What the installation's pods request at their minimum replicas, and a job. One 8-vCPU node isn't enough: two are. With only an autoscaler, the first install waits on it, so a pool minimum of two 8-vCPU nodes is smoother. The preflight reports what's free now. |
| The control plane reachable by Dosu: its DNS endpoint open to outside traffic | IAM checks each request there, so Dosu needs no authorized network. With the IP endpoint, its authorized networks must admit Dosu's CIDRs. |
| The nodes' service account (reported) | It must pull Dosu's image: the bootstrap's `node_service_account` (step 6). |
| The Filestore CSI driver (a warning) | A shared `/data` for the API and worker. Without it each pod gets its own. |
| Private services access on the cluster's VPC (reported) | Cloud SQL's private IP joins the VPC through it. Dosu makes it if there's none. |
| The only cluster in the project (a warning) | The Workload Identity pool is the project's: the same namespace and ServiceAccount in another cluster here would get the installation's accounts. |
| The project's Binary Authorization policy (a warning if it's your own) | Step 6 explains. |
| Domain restricted sharing (a warning) | The binding for Dosu's account fails unless Dosu's Cloud Identity customer ID is allowed. |
| The zone holds the domain (`--dns zone:…`) | Dosu validates the certificate and points the domain there. |
| Outbound HTTPS from pods | See below. |

The installation's pods need outbound HTTPS to these, and the script checks
the first seven from a throwaway pod. Give the list to whoever runs your
firewall or proxy:

- `telemetry.dosu.dev`: Dosu's license check and heartbeats. The first-admin
  job won't open sign-in without an answer from it.
- `api.openai.com` and `api.anthropic.com` (or the base URLs you'll use
  instead).
- Google sign-in: `accounts.google.com`, `oauth2.googleapis.com`,
  `www.googleapis.com`. Or, with another provider (step 5), the provider
  itself, at the public `https` addresses its OpenID Connect configuration
  names: your Okta domain for Okta, `login.microsoftonline.com` among them
  for Microsoft Entra, the issuer's host for another provider. The auth
  service and the job that gives it the provider both call it. With
  `--sign-in-host` (step 2), the script checks that host in place of
  Google's.
- Google's APIs: Secret Manager, Cloud Storage and the Cloud SQL Admin API
  (`*.googleapis.com`, through Cloud NAT or Private Google Access).
- The image registry: your copy's, in this project, through Private Google
  Access. Only step 4, wherever you run it, reaches Dosu's
  (`us-docker.pkg.dev`).

## 4. Verify the image's signature

Every release image is multi-arch (amd64 and arm64) and signed with cosign by
Dosu's release workflow; the signature travels with the image. Check the
digest from H1 before anything runs it, as the principal Dosu granted:

```bash
IMAGE=us-docker.pkg.dev/dosu-artifacts/dosu-adx/dosu-adx   # H1
gcloud auth print-access-token | cosign login us-docker.pkg.dev -u oauth2accesstoken --password-stdin
cosign verify $IMAGE@sha256:DIGEST \
  --certificate-identity https://github.com/dosu-ai/dosu-adx/.github/workflows/release.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com > /dev/null && echo verified
```

The identity and issuer are in H1 and in the release's notes on GitHub. A
failure means don't deploy: tell Dosu.

Your nodes pull from a copy in this project. Copy the image and its signature
into an Artifact Registry repository named `adx-…` (so the nodes' grant in
step 6 covers it), then verify the copy. The cluster's admission policies
admit the installation's pods only from that repository, and only by digest.

Copy it with `oras`, which brings the signature along: cosign 3 keeps it as
an OCI referrer, which `cosign copy` skips.

```bash
REG=REGION-docker.pkg.dev/PROJECT_ID/adx-mirror
gcloud artifacts repositories create adx-mirror --repository-format docker --location REGION
gcloud auth print-access-token | oras login REGION-docker.pkg.dev -u oauth2accesstoken --password-stdin
oras copy --recursive $IMAGE@sha256:DIGEST $REG/dosu-adx:VERSION
cosign verify $REG/dosu-adx@sha256:DIGEST --certificate-identity … --certificate-oidc-issuer …
```

The digest stays the same. Repeat this for each release before Dosu
upgrades to it.

## 5. The sign-in OAuth client

People sign in to the installation with their company accounts, through one
identity provider: Google Workspace, Okta, Microsoft Entra, or any other that
speaks OpenID Connect. You create its OAuth client, so sign-in stays under
your control. Whichever the provider, the client's redirect URI is
`https://ADX_DOMAIN/auth/v1/callback`, exactly.

- **Google Workspace.** In a Google Cloud project you own: Google Auth
  Platform → Audience: user type **Internal** (only your Workspace can use
  it). Then Clients → Create client: application type **Web application**,
  name `Dosu`, with that URI as its authorized redirect URI. Send Dosu the
  client ID.
- **Okta.** In the Okta Admin Console, create an app integration with the
  sign-in method **OIDC - OpenID Connect** and the application type **Web
  Application**, put that URI under Sign-in redirect URIs, and assign the app
  to the people who should use Dosu. Send Dosu your Okta domain, and the
  client ID from the app's General tab.
- **Microsoft Entra.** In the Microsoft Entra admin center, register an app
  for a **single tenant**, add that URI as a redirect URI for the **Web**
  platform, and create a client secret under Certificates & secrets. Send
  Dosu the directory (tenant) ID and the application (client) ID from the
  app's Overview. People need an email address in the directory: Microsoft
  sends none for an account without one, and its sign-in is refused.
- **Another OpenID Connect provider** (Keycloak, Ping, OneLogin, JumpCloud,
  Auth0 and others). Create a client for a web application with that
  redirect URI. Send Dosu the provider's issuer URL, the client's ID, and a
  name for the sign-in button. Its ID tokens have to carry the `email`
  claim.

The auth service knows a person by their email address, whichever provider
signs them in. So the provider is trusted for those addresses: connect one
where only your company creates accounts.

None of those is secret; the client's secret is. Google shows it on the
client's page, Okta on the app's General tab, and Microsoft Entra shows the
secret's Value once. Your operator keeps it for step 9 and nowhere else.

With any provider but Google, the installation's auth service reads the
provider's configuration itself, and only at a public `https` address: it
refuses an issuer on a private network address (10.x, 172.16.x, 192.168.x) or
without `https`. It, and a job the chart runs to give it the provider, reach
the provider from the cluster's pods (step 3).

```text
H4: sign-in OAuth client for Dosu

Identity provider: (Google Workspace, Okta, Microsoft Entra, or OpenID Connect)
Client ID:
Okta domain, Microsoft Entra tenant ID, or issuer URL: (not with Google Workspace)
Name on the sign-in button: (OpenID Connect only)
Google Cloud project: (Google Workspace only)
Redirect URI: https://ADX_DOMAIN/auth/v1/callback
```

## 6. Apply the bootstrap

One module, `dosu-gke-customer`, makes everything on your side in one apply.
In Google Cloud:

- `dosu-manager`, the service account Dosu acts as, with a narrow custom
  role and no `container.*` permission, plus `roles/container.clusterViewer`
  (the cluster's address, nothing inside it);
- the accounts of the four workloads that call Google's APIs, each trusting
  only its own Kubernetes ServiceAccount through Workload Identity, and
  `dosu-secrets`, which the External Secrets Operator reads secrets as;
- a grant that lets `dosu-manager` add a version to one secret,
  `dosu-license-key`, and read none, so Dosu writes the license key itself;
- with `node_service_account`, read access for your nodes to the Artifact
  Registry repositories in this project, which is how they pull Dosu's image;
- the bucket for Dosu's OpenTofu state;
- with `binauthz_policy = true`, the project's Binary Authorization policy
  (below).

In the cluster:

- the installation's namespace and ServiceAccounts;
- `dosu-manager`'s Role, in the `dosu` namespace only, with no access to
  Secrets, exec, logs or anything cluster-scoped;
- the admission policies that hold every pod of the installation to its own
  identity, command and image;
- the SecretStore.

The plan reads the cluster first and stops, with the command that fixes
it, if the cluster is missing or lacks Workload Identity or the Gateway API.

dosu-gcp-bootstrap's README
(`https://github.com/dosu-ai/byoc/blob/vX.Y.Z/deploy/gcp/modules/dosu-gcp-bootstrap/README.md`,
at H1's tag) lists exactly what Dosu may and may not do. Give it to whoever
reviews the change.

**Binary Authorization.** Setting the policy (`binauthz_policy = true`)
replaces the project's **whole** Binary Authorization policy, every cluster's
rules in it, not only the installation's. Leave it `false`, the setting below,
unless H1 names Dosu's attestors for your image and the project has no policy
of its own (the preflight's warning says if it has). With it off, the
installation's admission policies still admit only Dosu's image, by digest,
and you verified that digest's signature in step 4. In pull mode it must stay
`false`, or Argo CD's own pods are refused.

Then apply it one of two ways.

**From Cloud Shell** (push mode only), with nothing to install: open this link, with H1's tag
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

module "dosu" {
  source = "github.com/dosu-ai/byoc//deploy/gcp/modules/dosu-gke-customer?ref=vX.Y.Z" # H1's tag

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
  # create_kms_key   = true     # a CMEK key for the installation's data
  # vertex_ai_access = true     # the installation's models on Vertex AI in this project (H1 says): no model API keys
  # pull_mode        = true     # pull mode: your Argo CD installs the chart, and dosu-manager gets no cluster role
}

output "bootstrap" {
  value = module.dosu.bootstrap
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
two halves separately instead: `dosu-gcp-bootstrap` with `runtime = "gke"`,
then `dosu-k8s-bootstrap` with the first one's `gke` output. Each module's
README at H1's tag shows how.

## 7. Check it, and send H5

```bash
kubectl get secretstore -n dosu dosu     # STATUS Valid: ESO can act as dosu-secrets
```

`InvalidProviderConfig` for a minute after the apply is IAM catching up.

Then run the preflight again, after the bootstrap (the Cloud Shell tutorial
does this for you). It checks:

- that the SecretStore is `Valid`;
- that the four ServiceAccounts carry their Workload Identity annotation.

It also writes `dosu-bootstrap.json`, the bootstrap's outputs (emails and
names only, no secret values), and prints H5:

```bash
./gke-preflight.sh after --project PROJECT_ID --cluster CLUSTER_NAME --location LOCATION \
  --bootstrap-dir $W/bootstrap > h5.txt
```

Add one line to `h5.txt` for step 4, `Image signature: verified for
sha256:…` and `Copied to REGISTRY/dosu-adx@sha256:…`,
then give your operator `h5.txt` and `dosu-bootstrap.json` to send.

Dosu takes it from here. Your next step is step 8 if H6 arrives, otherwise
step 9 when H3 arrives.

## 8. Delegate the domain (only with DNS plan `delegate`)

With `zone:…` or `dosu`, skip this step: there's nothing for you to do.

H6 gives four Cloud DNS name servers (`ns-cloud-…googledomains.com`). At the
DNS provider for the parent domain, add four `NS` records named for the
installation's subdomain (for `dosu.example.com` under `example.com`, the name
`dosu`), one per name server. Then:

```bash
dig +short NS ADX_DOMAIN @1.1.1.1     # the four name servers
```

Then tell Dosu: "H6 done: the four name servers answer at 1.1.1.1." Dosu
can't finish the certificate until this answers.

## 9. Fill your secrets (after H3)

H3 says Dosu's platform stack has made the installation's secrets, empty, and
that the license key is already in `dosu-license-key` (Dosu may add a version
to that one secret, and read none). Fill the sign-in client's secret from step 5 in Secret Manager.

By default, leave model keys empty. An admin can connect models in the
dashboard during onboarding or later in **Settings → Models**. Dosu encrypts
keys saved there. Sessions are captured immediately and wait for model setup
before analysis.

If you prefer to supply keys through the deployment, tell Dosu before the
app stack is applied. Agree on which keys to provide, uncomment the matching
lines below and list only those variable names in `ADX_MODEL_KEYS` for the
preflight. For both keys use `ADX_MODEL_KEYS="OPENAI_API_KEY ANTHROPIC_API_KEY"`.
Keep all values out of messages, transcripts and configuration files. Have
your operator run these prompts in their own terminal.

```bash
put() { printf '%s: ' "$1"; read -rs v; echo
        printf %s "$v" | gcloud secrets versions add "$1" --project PROJECT_ID --data-file=- > /dev/null && echo "  set"
        unset v; }
# put dosu-openai-api-key
# put dosu-anthropic-api-key
put dosu-google-client-secret    # Google Workspace; with any other provider, instead:
# put dosu-oidc-client-secret
```

With the installation's models on Vertex AI (`vertex_ai_access`), skip the two
model keys: the API and the worker call the models as their own service
accounts. Enable the models the installation uses (Claude, and OpenAI's
partner models) in Model Garden first, which accepts their terms, and replace `ADX_MODEL_KEYS=""` in the command below with
`ADX_MODEL_KEYS="" ADX_LLM_PROVIDER=vertex`. Each Claude model is enabled on
its own (a form and Marketplace terms, in the console), and OpenAI's GPT-6
models are not offered to every project: before choosing Vertex, check that
`openai/gpt-6-luna` and `openai/gpt-6.1-sol` answer on the project's
`endpoints/openapi/chat/completions`. A 404 means they aren't, and the GPT
models need OpenAI's API instead (Dosu sets `llm.gpt_provider = "openai"` and
you fill `dosu-openai-api-key`).

The other client's secret stays empty: nothing reads it. So does
`dosu-openai-embedding-api-key`, unless Dosu asks for a separate embedding
key.

The preflight checks the required secrets and the license. With model keys
provided ahead of time, it looks up each model at OpenAI and Anthropic
without spending tokens. On Vertex AI it sends a small request per model. A key goes from
Secret Manager straight into the request's headers and is never printed, and a
model your key or project can't use fails here, not after the install. Pass
`--skip-models` to check only that the secrets have values, reading none. The
preflight prints your reply to H3:

```bash
ADX_MODEL_KEYS="" ./gke-preflight.sh secrets --project PROJECT_ID --cluster CLUSTER_NAME --location LOCATION > h3-done.txt
```

Give your operator `h3-done.txt` to send. In push mode Dosu installs the
release next, and sends H7 when it's up. In pull mode, HP comes next (step
9a).

## 9a. Install the chart with Argo CD (pull mode only, after HP)

HP carries the release's tag and image digest, and `chart-values.yaml`: the
values Dosu's app stack would have installed with. It holds names, addresses
and Secret Manager references, never a secret value. In your GitOps
repository, commit:

- `dosu/chart-values.yaml`, HP's file as it came. Don't edit it: Dosu sends a
  new one with each release.
- `dosu/overrides.yaml`, yours, applied over Dosu's: replicas, resources,
  `nodeSelector`, tolerations. `{}` to start.
- The Application, as in the chart's README (deploy/k8s/chart/dosu/README.md,
  Installing with Argo CD), with `targetRevision` HP's tag, both value files,
  your repository as the `values` source, `CreateNamespace=false` (the
  bootstrap made `dosu`) and `ServerSideApply=true`.

Argo CD reads your repository with its own credential, such as a read-only
deploy key. Once the Application syncs, watch it:

```bash
kubectl -n argocd get application dosu -w        # Synced, Healthy
kubectl -n dosu get jobs,pods
kubectl -n dosu get gateway dosu                  # PROGRAMMED True, a few minutes after
kubectl -n dosu get pods -o jsonpath='{.items[*].spec.containers[*].image}' | tr ' ' '\n' | sort -u
```

Every image in `dosu` should end in HP's digest. The first sync takes 5 to 15
minutes: the jobs run first (Argo CD runs Helm's hooks as its own), and while
the cluster autoscaler adds a node the Application can show `Degraded` with
pods `Pending`. With a first admin named in H2, the `dosu-first-admin-named`
job runs after the sync, as a PostSync hook.

If the sync fails, `kubectl -n argocd describe application dosu` names the
resource; `ExternalSecret/dosu-secrets` failing means a secret in step 9 has
no version yet. Then send:

```text
HP done: the chart synced

Application: dosu, revision <your commit>, Synced and Healthy at <time>
Chart: dosu-ai/byoc <HP's tag>
Images: every image in dosu at sha256:<HP's digest>
Gateway dosu: PROGRAMMED True
```

Dosu checks the installation from outside and sends H7.

## 10. Make the first admin

H7 says which of the two applies.

**If you named the first admin in H2**, there is nothing to run. Within
seven days of H7, that person opens `https://ADX_DOMAIN/auth/sign-in` and
signs in with that email. No one else can sign in until they have. After
seven days, run the job below instead.

**If you didn't**, when H7 arrives (the URL, and this same command), with
the person who will be the first admin at hand:

```bash
kubectl -n dosu create job --from=cronjob/dosu-first-admin dosu-first-admin-$(date +%s)
kubectl -n dosu logs -f job/dosu-first-admin-…     # the name the last command printed
```

The log should say `licensed to <customer>` and then that for ten minutes
the next account to sign in at `/auth/sign-in` is the first admin. Within
those ten minutes, the person opens `https://ADX_DOMAIN/auth/sign-in` in a
browser and signs in, and must finish within five minutes of opening it
(the sign-in's state expires then). With Google, use a Workspace account,
not `@gmail.com`: its Workspace becomes the organization, and everyone else
in it joins as a member. With another provider, the organization is named
after the domain of the first admin's email address, and everyone the
provider signs in joins as a member.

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

- **Logs, when Dosu asks.** `dosu-manager` can't read pod logs or Cloud
  Logging, by design. If Dosu asks for a job's or pod's log (`kubectl -n
  dosu logs job/dosu-init`, say), read it first, then share what's relevant,
  never a secret.
- **A support window, when Dosu needs to debug.** Rather than sending logs
  one by one, set `support_window_expires` in your bootstrap to a time at
  most 7 days ahead (`"2026-12-12T17:00:00Z"`) and apply: `dosu-manager` may
  read the `dosu` namespace's containers' logs (a log view, `dosu-support`,
  that holds only theirs) until then, and
  the grant stops working by itself at that time. No audit log or other
  workload's logs are in its view. Nothing else changes: no data, secrets or
  access in the cluster. Opening one for the first install saves most log
  requests. Set it back to null and apply to close it early. To audit
  Dosu's reads, turn on Data Access audit logs (`DATA_READ`) for Cloud
  Logging first: Google Cloud leaves them off.
- **Watch the audit logs** for `dosu-manager@PROJECT_ID.iam.gserviceaccount.com`:
  the project's Admin Activity audit log records every change it makes, and
  GKE's records its requests to the cluster. Send them somewhere Dosu can't
  reach, such as an organization-level sink.
- **Admission warnings.** `kubectl get events -n dosu | grep -i admission`.
  After the first upgrade with none, set `admission_mode = "deny"` and
  apply your bootstrap again.
- **Each release**: step 4 for the new digest, before Dosu upgrades. In
  pull mode the upgrade is yours to land: HP arrives with the new tag and
  `chart-values.yaml`; commit the file and the Application's
  `targetRevision` together, in one commit, then send "HP done" as in step
  9a. The two move together because the admission policies admit images
  only by the digest the values name.
- **Changing the sign-in client's secret** in `dosu-oidc-client-secret` (any
  provider but Google): add a version as in step 9. The auth service keeps
  the secret the chart's sign-in job gave it, and the job runs on its own
  only when Dosu installs or upgrades the release. So once the External
  Secrets Operator has copied the new value into `dosu-secrets` (its refresh
  interval, an hour by default), run the job again:
  `kubectl -n dosu create job --from=cronjob/dosu-sign-in dosu-sign-in-$(date +%s)`.
- **Revoking Dosu's access:** `dosu_access = false`, apply, and, to end tokens
  already minted (an hour at most),
  `gcloud iam service-accounts disable dosu-manager@PROJECT_ID.iam.gserviceaccount.com`.
  The installation keeps running. Enable it again before you restore access.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| The plan stops at `data.google_container_cluster.this`: "must exist … with Workload Identity" or "needs the Gateway API" | The cluster is missing, in another project, or lacks the feature: run the command the message gives, then plan again. |
| `Permission 'iam.serviceAccounts.setIamPolicy' denied … (or it may not exist)` | The project's Workload Identity pool doesn't exist yet: the cluster with Workload Identity must come first. |
| `not in permitted organization` on Dosu's binding | Domain restricted sharing: allow Dosu's Cloud Identity customer ID (H1) for this project. |
| `kubectl get secretstore` isn't `Valid` after a few minutes | ESO can't act as `dosu-secrets`: `kubectl describe secretstore -n dosu dosu`. Check ESO's ServiceAccount `dosu-secrets` carries the annotation and the node pools use `GKE_METADATA`. |
| `violates PodSecurity "restricted:latest"` | You ran a check pod in `dosu`. Run it in another namespace. |
| Pods stay in `ImagePullBackOff` with `failed to fetch oauth token` | The nodes' account can't read your copy's repository: set `node_service_account` (H2) and apply again. |
| The first-admin job fails with `ADX_LICENSE_KEY is empty` | ESO hasn't synced the key Dosu wrote (H3): `kubectl get externalsecret -n dosu`. Ask Dosu. |
| `could not reach https://telemetry.dosu.dev/v1/license` | Step 3: the pods have no way out to it. |
| `Dosu does not recognize ADX_LICENSE_KEY, or it was revoked` | Ask Dosu to check the license and write the key again. |
| `/auth/sign-in` says only the first admin this installation names can sign in first | Someone other than the email named in H2 tried. The named person signs in first, then everyone the provider signs in can (with Google, everyone in the Workspace). To name someone else, ask Dosu to change it, or wait out the seven days and run the job. |
| `the organization exists already, so nothing opened` | The first admin already signed in. Admins sign in as usual. |
| `400: OAuth callback with invalid state: token is expired` | More than five minutes between opening `/auth/sign-in` and finishing the provider's sign-in. Start again; if ten minutes have passed since the job, run it again first. |
| "This Google account can't sign in here." | The account isn't in the organization's Workspace (or is `@gmail.com`). |
| The provider's own page shows an error at the first sign-in | A wrong client ID, secret or redirect URI (step 5) shows there. After you change the secret, run the sign-in job again ([After the deployment](#after-the-deployment)). |
| The login page says sign-in isn't set up yet | With a first admin named in H2, that page is only the home page's: the named person goes straight to `https://ADX_DOMAIN/auth/sign-in`. Otherwise no first admin yet: step 10. |
| `ERR_NAME_NOT_RESOLVED` though `dig @1.1.1.1` answers | Your machine cached the name before the record existed (up to 15 minutes). macOS: `sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder`; Chrome: clear `chrome://net-internals/#dns`. |
| `kubectl` times out (`dial tcp …:443: i/o timeout`) | The IP endpoint's authorized networks don't admit you: use the DNS endpoint (`--enable-dns-access`, then `gcloud container clusters get-credentials … --dns-endpoint`). |
| `gcloud container clusters get-credentials` changed your other contexts | It writes `~/.kube/config` unless `KUBECONFIG` is set: set it to a file of this cluster's own first. |
