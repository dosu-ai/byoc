# Deploying Dosu on Cloud Run: the customer's agent

You are a coding agent working for a Dosu customer, in the customer's own
Google Cloud project, with their credentials. Together with the Dosu team, who
work from their own side at the same time, you are standing up the customer's
Dosu installation on Cloud Run in that project. Below, "Dosu" alone means the
Dosu team, and "the installation" means what you deploy. Your side is small
and stays in your hands: you create the service account Dosu deploys through,
the runtime accounts, the image signature policy, and fill the secrets only
you hold. Dosu then deploys everything else as that account, and can't read
your data or your secrets.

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
| H1 | Dosu → you | Kickoff: release, image digest, Dosu's service account and attestor | 1 |
| H2 | you → Dosu | Environment report | 2–3 |
| H3 | Dosu → you | The platform is up and the license key is in place: fill your secrets | 9 |
| H4 | you → Dosu | Your sign-in OAuth client: the identity provider and the client's ID | 5 |
| H5 | you → Dosu | Bootstrap done, with its outputs | 7 |
| H6 | Dosu → you | Name servers to delegate (only with DNS plan `delegate`) | 8 |
| H7 | Dosu → you | Ready for the first admin | 10 |
| H8 | you → Dosu | First admin signed in | 10 |
| H9 | Dosu → you | Close-out: Dosu's checks passed | after |

H6 comes before H3 when it comes at all. Dosu may also ask, at any point,
for a log it can't read itself (see [After the deployment](#after-the-deployment)).

Keep the messages you send and receive with the working files (below): they
are the record of this deployment on your side.

## Rules

- **Secrets never pass through you or a message.** The sign-in
  client's secret and any deployment-managed model keys go straight from your operator's
  clipboard into Secret Manager. Prepare the command; let your operator run
  it in their own terminal, where it prompts for the value (step 9). Don't
  echo a secret, write it to a file in a repository, or put it in a
  `*.tfvars` file or a message to Dosu.
- **Never give Dosu credentials.** Dosu reaches the project only by minting
  short-lived tokens for `dosu-manager`, from its own service account. No
  keys. If Dosu seems to need more access, that's a bug in the procedure:
  tell your operator and stop.
- **Don't apply the platform or app stacks.** Those are Dosu's.
- **Pin one release.** Use H1's release tag in every module `ref` below.
- **Review every plan.** Run `tofu plan -out=…`, read what it creates, then
  apply the saved plan.

## What your operator needs

- A Google Cloud project dedicated to the installation, with billing on.
  Nothing else should run in it: the bootstrap sets its Binary Authorization
  policy, which would block other images.
- Owner on that project, plus `roles/orgpolicy.policyAdmin` on it (the
  preflight says whether you have it, and what changes if you don't). With
  a Shared VPC, the right to grant `roles/compute.networkUser` on its
  subnet; with your own Cloud KMS key, the right to grant access to it.
- OpenTofu 1.8 or later (or Terraform 1.8), `gcloud`, `jq`, `curl`, `dig`.
  Cloud Shell has all but OpenTofu, which step 6 installs there. `cosign` 3.x
  only to check the image's signature yourself, and `oras` only to keep your
  own copy of it (step 4).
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

Keep the working files (the bootstrap configuration, its state, plans) in
one folder outside any repository, `$W` below, or wherever the customer
keeps its infrastructure code and state.

## 1. Read the kickoff

H1, from Dosu: the release tag, where to get the preflight script, the image
digest and how to verify its signature, Dosu's control-plane service account
(`dosu_service_account`), Dosu's Binary Authorization attestor
(`binauthz_attestors`), Dosu's Cloud Identity customer ID, and an "Open in
Cloud Shell" link. If any is missing, ask for it before you go on.

The image is private, in Dosu's Artifact Registry repository,
`us-docker.pkg.dev/dosu-artifacts/dosu-adx/dosu-adx`, and Cloud Run pulls it
from there: Dosu lets your project's Cloud Run service agent
(`service-PROJECT_NUMBER@serverless-robot-prod.iam.gserviceaccount.com`, which
H2 names) and `dosu-manager` read it for as long as your license runs, and
nothing else. You copy nothing, at the install or at any upgrade.

If your organization requires images to come from a registry of its own, or
the project is inside a VPC Service Controls perimeter that Dosu's registry is
outside of, keep your own copy instead (step 4, *Your own copy*): tell Dosu
which Google account, group or service account of yours copies it when you
reply to H1, and wait for Dosu to confirm it before step 4.

## 2. Run the preflight

One script checks the project, your access and your organization's
policies, then prints H2, the environment report, ready to send. Get it at
H1's tag (H1 says where), read it, and run it as the project's Owner, with
`gcloud` signed in (Cloud Shell is). It changes nothing:

```bash
chmod +x cloudrun-preflight.sh
./cloudrun-preflight.sh before --project PROJECT_ID --region REGION \
  --domain ADX_DOMAIN \
  --dns delegate \
  --dosu-customer-id CUSTOMER_ID_FROM_H1 \
  --workspace-domains example.com \
  --alert-emails sre@example.com \
  --first-admin-email ana@example.com \
  > h2.txt
```

- `--dns`: `zone:ZONE_NAME` if a Cloud DNS zone in this project already holds
  the installation's domain or its parent (`zone:PROJECT/ZONE_NAME` for one in
  another project), or `delegate` if Dosu should create a zone for the
  installation's domain and you'll delegate to it from the parent domain's DNS
  (step 8), or `dosu` to use the hostname of Dosu's that H1 offers (such as
  `acme.cloud.dosu.dev`) as `--domain`: Dosu creates its zone in your project
  and delegates to it from Dosu's own DNS, so you touch no DNS at all. Pick
  `dosu` if you don't want to change your DNS now; moving the installation to
  a domain of yours later means a new redirect URI at your identity provider
  and a certificate, which Dosu does in an upgrade.
- `--first-admin-email`: optional. The person who will be the installation's
  first admin, if you know who it is now. The first sign-in then opens to that
  email alone, for seven days after the install, so no one needs to run a job.
  Leave it out to choose on the day (step 10). With Google Workspace it must
  be in one of the `--workspace-domains`, your Workspace's domains; with
  another provider, leave `--workspace-domains` out.
- `--shared-vpc-subnet HOST_PROJECT/REGION/SUBNET` if the installation runs in
  a subnet of your Shared VPC instead of a network of its own.
- `--kms create` for a customer managed key the bootstrap makes, or
  `--kms projects/…/cryptoKeys/KEY` for one of yours.
- `--image-source`: leave it out to have Cloud Run pull from Dosu's
  registry, or `projects/P/locations/L/repositories/R` for the repository
  you copy the image into instead (step 4, *Your own copy*).

Each check prints `ok`, `warn` or `FAIL`; a failure prints what fixes it.
Fix them and run it again until it ends without `FAIL` (step 3 says what
each check is for). Then give `h2.txt` to your operator to send to Dosu. It
holds IDs and names only.

## 3. What the preflight checks

| Requirement | Why |
| --- | --- |
| Billing on | Nothing else can be created. |
| You can set IAM policies, create roles and service accounts, enable APIs, create buckets and set the Binary Authorization policy | What applying the bootstrap takes: Owner, plus the next row. |
| `roles/orgpolicy.policyAdmin` (or a parent that already does its work) | The bootstrap sets two project policies: one makes Cloud Run check image signatures, the other exempts the project from `run.managed.requireInvokerIam`. |
| Domain restricted sharing allows Dosu (`iam.allowedPolicyMemberDomains`) | The bootstrap lets Dosu's service account act as `dosu-manager`. If the policy is enforced, allow Dosu's Cloud Identity customer ID (H1) for this project first. |
| Invoker access: `check_off` or `all_users` | The installation's services are reached through the load balancer, which can't authenticate to them. `check_off` exempts the project from Cloud Run's invoker check and needs the policy admin role; `all_users` lets anyone invoke them past the check, which domain restricted sharing must allow. Either way only the load balancer and your VPC can reach them. The preflight picks the one your organization allows. |
| `sql.restrictPublicIp` and `compute.vmExternalIpAccess` enforced (a warning) | Without them, `dosu-manager` could give the database a public address. |
| Resource locations (a warning) | The region must be allowed. |
| Nothing else runs in the project (a warning) | The bootstrap's Binary Authorization policy admits only Dosu's images. |
| A Shared VPC subnet in the region, with Private Google Access and Cloud NAT (`--shared-vpc-subnet`) | The services call each other and Google's APIs from inside the VPC, and reach the internet through NAT. |
| No VPC Service Controls perimeter holds the project (a warning, when Cloud Run pulls from Dosu's registry) | Dosu's registry is outside your organization, so a perimeter blocks the pull unless it lets it through. Otherwise keep your own copy (step 4). |
| The key is in the region (`--kms`) | Cloud SQL, the buckets and the secrets use it there. |
| The zone holds the domain (`--dns zone:…`) | Dosu validates the certificate and points the domain there. |

The installation's workloads need outbound HTTPS to these. With its own
network, Dosu's platform stack makes Cloud NAT for them; with a Shared VPC, or
a firewall policy on egress, give the list to whoever runs your network:

- `telemetry.dosu.dev`: Dosu's license check and heartbeats. The first-admin
  job won't open sign-in without an answer from it.
- `api.openai.com` and `api.anthropic.com` (or the base URLs you'll use
  instead).
- Google sign-in: `accounts.google.com`, `oauth2.googleapis.com`,
  `www.googleapis.com`. Or, with another provider (step 5), the provider
  itself, at the public `https` addresses its OpenID Connect configuration
  names: your Okta domain for Okta, `login.microsoftonline.com` among them
  for Microsoft Entra, the issuer's host for another provider. The auth
  service and the job that gives it the provider both call it.
- Google's APIs, through Private Google Access.

## 4. Check the image

Your project checks every image itself, on every Cloud Run deploy: the
bootstrap's Binary Authorization policy admits only images Dosu's attestor
has signed at the path Cloud Run pulls them from, and Dosu attests each
release before it deploys. Neither you nor Dosu can skip that check without
changing the policy, which only you can. There's nothing to do here unless
you want to check the release's own signature too, or keep your own copy.

**The signature (optional).** Every release image is multi-arch (amd64 and
arm64) and signed with cosign by Dosu's release workflow; the signature
travels with the image. To check it yourself, ask Dosu to let a Google
account, group or service account of yours read the image, then check the
digest from H1 as it:

```bash
IMAGE=us-docker.pkg.dev/dosu-artifacts/dosu-adx/dosu-adx   # H1
gcloud auth print-access-token | cosign login us-docker.pkg.dev -u oauth2accesstoken --password-stdin
cosign verify $IMAGE@sha256:DIGEST \
  --certificate-identity https://github.com/dosu-ai/dosu-adx/.github/workflows/release.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com > /dev/null && echo verified
```

The identity and issuer are in H1 and in the release's notes on GitHub. A
failure means don't deploy: tell Dosu.

**Your own copy (only if you chose one in step 1).** Copy the image and its
signature into an Artifact Registry repository of yours, which Cloud Run then
pulls from instead, and verify the copy. Copy it with `oras`, which brings the signature
along: cosign 3 keeps it as an OCI referrer, which `cosign copy` skips.

```bash
IMAGE=us-docker.pkg.dev/dosu-artifacts/dosu-adx/dosu-adx   # H1
REG=REGION-docker.pkg.dev/PROJECT_ID/REPOSITORY
gcloud artifacts repositories create REPOSITORY --repository-format=docker --location=REGION --project=PROJECT_ID
gcloud auth configure-docker us-docker.pkg.dev,REGION-docker.pkg.dev   # Dosu's registry, as the principal Dosu granted, and yours
oras copy --recursive $IMAGE@sha256:DIGEST $REG/dosu-ai/dosu-adx:VERSION
cosign verify $REG/dosu-ai/dosu-adx@sha256:DIGEST \
  --certificate-identity https://github.com/dosu-ai/dosu-adx/.github/workflows/release.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com > /dev/null && echo verified
```

Tag it with the release's version (`gcloud artifacts docker tags add
$REG/dosu-ai/dosu-adx@sha256:DIGEST $REG/dosu-ai/dosu-adx:X.Y.Z`): Cloud Run
deploys the tag. The digest stays the same. Run the preflight with
`--image-source` set to this repository, and repeat this for each release
before Dosu upgrades to it.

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
without `https`. It, and a job Dosu's apply runs to give it the provider,
reach the provider through the project's NAT (step 3).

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

One module, `dosu-gcp-bootstrap`, makes everything on your side in one apply:

- the APIs the installation uses;
- `dosu-manager`, the service account Dosu acts as, with a narrow custom
  role, `dosuManager`, and no keys. Dosu's service account may mint
  short-lived tokens for it and for no other account;
- one grant beside the role: `dosu-manager` may add versions to
  `dosu-license-key`, and read none, so Dosu can put the license key it
  issues there itself;
- the runtime accounts the installation's workloads run as, each with only
  what its workload needs;
- the Binary Authorization policy, and the org policy that makes Cloud Run
  check it;
- the exemption from Cloud Run's invoker check (with `check_off`);
- the bucket for Dosu's OpenTofu state;
- with `create_kms_key`, a customer managed key, granted to the services
  that use it and not to `dosu-manager`.

The module's README
(`https://github.com/dosu-ai/byoc/blob/vX.Y.Z/deploy/gcp/modules/dosu-gcp-bootstrap/README.md`,
at H1's tag) lists exactly what Dosu may and may not do, and what still
rests on other controls. Give it to whoever reviews the change.

**In Cloud Shell, one click.** H1's "Open in Cloud Shell" link clones the
release into your Cloud Shell and opens a tutorial beside it that walks you
through this step: it installs OpenTofu, fills the configuration below from
H1 and H2, and applies it with your own credentials. Nothing runs as Dosu.
Then go on to step 7.

**Anywhere else**, `$W/bootstrap/main.tf`:

```hcl
terraform {
  required_version = ">= 1.8"
  required_providers {
    google      = { source = "hashicorp/google", version = ">= 6.0" }
    google-beta = { source = "hashicorp/google-beta", version = ">= 6.0" }
  }
  # backend: wherever you keep your own state
}

provider "google" {}
provider "google-beta" {}

module "dosu" {
  source = "github.com/dosu-ai/byoc//deploy/gcp/modules/dosu-gcp-bootstrap?ref=vX.Y.Z" # H1's tag

  project_id           = "PROJECT_ID"
  region               = "REGION"
  dosu_service_account = "…" # H1
  binauthz_attestors   = ["projects/…/attestors/…"] # H1
  invoker_access       = "check_off" # H2's "Invoker access"

  # Optional:
  # create_kms_key = true                    # H2's CMEK: create
  # kms_key_id     = "projects/…/cryptoKeys/…" # or your own key
  # shared_vpc_subnets = [{ project = "HOST", region = "REGION", name = "SUBNET" }]
  # require_binauthz_on_cloud_run = false    # only if a parent already enforces it (H2)
}

output "bootstrap" {
  value = module.dosu
}
```

```bash
export GOOGLE_CLOUD_QUOTA_PROJECT=PROJECT_ID   # the Org Policy API needs one
cd $W/bootstrap
tofu init
tofu plan -out=plan.out     # about 80 to add
tofu apply plan.out         # a minute or two
```

**With your own DNS zone in another project** (`--dns zone:PROJECT/ZONE`),
grant `dosu-manager` `roles/dns.admin` on that zone. **With your copy in
another project**, grant it `roles/artifactregistry.reader` on that
repository: Cloud Run refuses to deploy an image the deployer can't read.

## 7. Check it, and send H5

Run the preflight again, after the bootstrap. It checks that `dosu-manager`
exists and Dosu may act as it, the state bucket, and the Binary
Authorization policy; it writes `dosu-bootstrap.json`, the bootstrap's
outputs (names and emails only, no secret values), and prints H5:

```bash
./cloudrun-preflight.sh after --project PROJECT_ID --bootstrap-dir $W/bootstrap > h5.txt
```

If you checked the signature in step 4, add `Image signature: verified for
sha256:…` to `h5.txt`, and with your own copy `Copied to REPOSITORY@sha256:…,
tagged X.Y.Z`. Then give your operator `h5.txt` and `dosu-bootstrap.json` to
send.

Dosu takes it from here. Your next step is step 8 if H6 arrives, otherwise
step 9 when H3 arrives.

## 8. Delegate the domain (only with DNS plan `delegate`)

With `zone:…` or `dosu`, skip this step: there's nothing for you to do.

H6 gives four Cloud DNS name servers. At the DNS provider for the parent
domain, add four `NS` records named for the installation's subdomain (for
`dosu.example.com` under `example.com`, the name `dosu`), one per name server.
Then:

```bash
dig +short NS ADX_DOMAIN @1.1.1.1     # the four name servers
```

Then tell Dosu: "H6 done: the four name servers answer at 1.1.1.1." Dosu
can't finish the certificate until this answers.

## 9. Fill the provided secrets

H3 says Dosu's platform stack is up, so the secrets exist, and that Dosu has
put the license key in `dosu-license-key`. Fill the sign-in client's secret from step 5 in Secret Manager.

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
P=PROJECT_ID
put() { printf '%s: ' "$1"; read -rs v; echo
        printf '%s' "$v" | gcloud secrets versions add "$1" --project "$P" --data-file=- > /dev/null && echo "  set"
        unset v; }
# put dosu-openai-api-key
# put dosu-anthropic-api-key
put dosu-google-client-secret    # Google Workspace; with any other provider, instead:
# put dosu-oidc-client-secret
```

The other client's secret stays empty: nothing reads it. So does
`dosu-openai-embedding-api-key`, unless Dosu asks for a separate embedding
key.

Then check the required secrets, including the license, without reading any,
and send the reply it prints:

```bash
ADX_MODEL_KEYS="" ./cloudrun-preflight.sh secrets --project PROJECT_ID > h3-done.txt
```

Dosu applies the app stack once it has this.

## 10. Make the first admin

H7 says which of the two applies.

**If you named the first admin in H2**, there is nothing to run. Within
seven days of H7, that person opens `https://ADX_DOMAIN/auth/sign-in` and
signs in with that email. No one else can sign in until they have. After
seven days, run the job below instead.

**If you didn't**, when H7 arrives (the URL, and this same command), with
the person who will be the first admin at hand:

```bash
gcloud run jobs execute dosu-first-admin --project PROJECT_ID --region REGION --wait
gcloud logging read 'resource.type="cloud_run_job" AND resource.labels.job_name="dosu-first-admin"' \
  --project PROJECT_ID --freshness 10m --format 'value(textPayload)'
```

The log should say `licensed to <customer>` and then that for ten minutes the
next account to sign in at `/auth/sign-in` is the first admin. Within those
ten minutes, the person opens `https://ADX_DOMAIN/auth/sign-in` in a browser
and signs in, and must finish within five minutes of opening it (the
sign-in's state expires then). With Google, use a Workspace account, not
`@gmail.com`: its Workspace becomes the organization, and everyone else in it
joins as a member. With another provider, the organization is named after
the domain of the first admin's email address, and everyone the provider
signs in joins as a member.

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

- **Logs, when Dosu asks.** `dosu-manager` can't read logs, by design: they
  can hold your data. If Dosu asks for a job's or service's log (`gcloud
  logging read 'resource.labels.job_name="dosu-init-…"' --project …`, say),
  read it first, then share what's relevant, never a secret. To let Dosu
  read logs itself, open a support window instead (below).
- **A support window, when Dosu needs to debug.** Rather than sending logs one
  by one, set `support_window_expires` in your bootstrap to a time at most 7
  days ahead (`"2026-12-12T17:00:00Z"`) and apply: `dosu-manager` may read the
  installation's services', jobs' and worker pools' logs (a log view,
  `dosu-support`, that holds only theirs) until then, and the grant stops
  working by itself at that time. No audit log or other workload's logs are in
  its view. Nothing else changes: no data, secrets or access in the cluster.
  Opening one for the first install saves most log requests. Set it back to
  null and apply to close it early. To audit Dosu's reads, turn on Data Access
  audit logs (`DATA_READ`) for Cloud Logging first: Google Cloud leaves them
  off.
- **Watch the audit log** for `dosu-manager`'s changes: the project's Admin
  Activity audit log names it on each one, a job's command included, and it
  can neither read nor turn that log off. Send it somewhere Dosu can't reach,
  such as an organization-level sink to your SIEM.
- **Rotating a secret you filled** (a new LLM key): add a version as in step
  9, then ask Dosu to restart the services, which read `latest` only when an
  instance starts. For `dosu-oidc-client-secret`, ask Dosu to run the sign-in
  job again instead: the auth service keeps the secret that job gave it.
- **Each release**: nothing to do; Dosu tells you before each upgrade. With
  your own copy, step 4 for the new digest, before Dosu upgrades.
- **Revoking Dosu's access:** `dosu_access = false` in `$W/bootstrap`, and
  apply. Tokens Dosu already minted last up to an hour: to stop them at once,
  `gcloud iam service-accounts disable dosu-manager@PROJECT_ID.iam.gserviceaccount.com`
  as well. The installation keeps running.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| The bootstrap's apply: "not in permitted organization" | Domain restricted sharing: allow Dosu's customer ID (H1) for the project, then apply again. |
| The bootstrap's apply: "The orgpolicy.googleapis.com API requires a quota project" | `export GOOGLE_CLOUD_QUOTA_PROJECT=PROJECT_ID`, or `gcloud auth application-default set-quota-project PROJECT_ID`. |
| The bootstrap's apply: `dosuManager` "already exists" or "deleted" | GCP keeps a deleted custom role's ID for up to 37 days: `gcloud iam roles undelete dosuManager --project=PROJECT_ID`, then apply. |
| `cloudrun-preflight.sh secrets`: `dosu-license-key has no value` | Dosu hasn't written it yet (H3). Ask Dosu. |
| The first-admin job: `could not reach https://telemetry.dosu.dev/v1/license` | Step 3: the workloads have no way out to it (NAT, or an egress firewall rule). |
| The first-admin job: `Dosu does not recognize ADX_LICENSE_KEY, or it was revoked` | Ask Dosu to check the license and write the key again. |
| `/auth/sign-in` says only the first admin this installation names can sign in first | Someone other than the email named in H2 tried. The named person signs in first, then everyone the provider signs in can (with Google, everyone in the Workspace). To name someone else, ask Dosu to change it, or wait out the seven days and run the job. |
| `the organization exists already, so nothing opened` | The first admin already signed in. Admins sign in as usual. |
| `400: OAuth callback with invalid state: token is expired` | More than five minutes between opening `/auth/sign-in` and finishing the provider's sign-in. Start again; if ten minutes have passed since the job, run it again first. |
| "This Google account can't sign in here." | The account isn't in the organization's Workspace (or is `@gmail.com`). |
| The provider's own page shows an error at the first sign-in | A wrong client ID, secret or redirect URI (step 5) shows there. After you change the secret, ask Dosu to run the sign-in job again. |
| The login page says sign-in isn't set up yet | With a first admin named in H2, that page is only the home page's: the named person goes straight to `https://ADX_DOMAIN/auth/sign-in`. Otherwise no first admin yet: step 10. |
| `ERR_NAME_NOT_RESOLVED` though `dig @1.1.1.1` answers | Your machine cached the name before the record existed. macOS: `sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder`; Chrome: clear `chrome://net-internals/#dns`. |
| `tofu init` can't find credentials | `gcloud auth application-default login` (Cloud Shell has them already). |
