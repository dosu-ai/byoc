# Deploying Dosu on ECS: the customer's agent

You are a coding agent working for a Dosu customer, in the customer's own AWS
account, with their credentials. Together with the Dosu team, who work from
their own side at the same time, you are standing up the customer's Dosu
installation on ECS with Fargate in an AWS account dedicated to it. Below,
"Dosu" alone means the Dosu team, and "the installation" means what you
deploy. Your side is small and stays in your hands: you create the role Dosu
deploys through, the workloads' roles and the secrets. Dosu then deploys
everything else through that role, and can't read your data or your secrets.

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
| H1 | Dosu → you | Kickoff: release, image digest, Dosu's role ARN, your external ID | 1 |
| H2 | you → Dosu | Environment report | 2–3 |
| H3 | Dosu → you | The license key is in place (Dosu writes it into your account; nothing for you to do) | after 8 |
| H4 | you → Dosu | Your identity provider's OAuth client: its ID, and the provider | 5 |
| H5 | you → Dosu | Bootstrap done, with its outputs | 8 |
| H6 | Dosu → you | Name servers to delegate (only with DNS plan `delegate`) | 9 |
| H7 | Dosu → you | Ready for the first admin | 10 |
| H8 | you → Dosu | First admin signed in | 10 |
| H9 | Dosu → you | Close-out: Dosu's checks passed | after |

Dosu may also ask, at any point, for a log it can't read itself (see [After
the deployment](#after-the-deployment)).

Keep the messages you send and receive with the working files (below): they
are the record of this deployment on your side.

## Rules

- **Secrets never pass through you or a message.** The
  sign-in client's secret and any deployment-managed model keys go straight from your operator's
  clipboard into Secrets Manager. Prepare the command; let your operator run
  it in their own terminal, where it prompts for the value (step 7). Don't
  echo a secret, write it to a file in a repository, or put it in a
  `*.tfvars` file or a message to Dosu.
- **Never give Dosu credentials.** Dosu reaches the account only by assuming
  `dosu-manager` with the external ID. If Dosu seems to need more
  access, that's a bug in the procedure: tell your operator and stop.
- **Don't apply the platform or app stacks.** Those are Dosu's.
- **Pin one release.** Use H1's release tag in every module `ref` below.
- **Review every plan.** Run `tofu plan -out=…`, read what it creates, then
  apply the saved plan.

## What your operator needs

- **An AWS account dedicated to the installation**, ideally a new member
  account in your AWS Organization, with nothing else in it. Where AWS can't
  scope a permission to the installation's resources by name (most of EC2, ECS
  and RDS), `dosu-manager`'s cover the account.
- An IAM identity with admin on that account (not the root user).
- OpenTofu 1.10 or later (or Terraform 1.11), the AWS CLI v2, `jq`,
  `cosign` 3.x, `oras`, `dig`, `curl`.
- Access to the DNS for the installation's domain (unless you use a hostname
  of Dosu's, below), and admin access to the identity provider people will
  sign in through, for its OAuth client (step 5): a Google Cloud project of
  your Google Workspace, or Okta, Microsoft Entra or another OpenID Connect
  provider.
- The person who will be the installation's first admin, with an account at
  that provider (with Google, in the Workspace that will use Dosu). If you
  know their email now, give it to the preflight (step 2) and they can sign in
  any time in the week after H7. If not, they need to be available during
  step 10.

Keep the working files (the bootstrap configuration, its state, plans) in one
folder outside any repository, `$W` below, or wherever the customer keeps
its infrastructure code and state.

## 1. Read the kickoff

H1, from Dosu: the release tag, where to get the preflight script, the image
digest and how to verify its signature, Dosu's control-plane role ARN, and
your external ID. If any is missing, ask for it before you go on.

The image is private, in Dosu's ECR repository,
`961884801455.dkr.ecr.us-west-2.amazonaws.com/dosu-adx`. The installation's
tasks pull only from this account's ECR in the installation's region, so you
copy each release, with its signature, into a repository here (step 4). Dosu
lets your AWS account read its repository, by account ID, for as long as your
license runs: nothing to log in to and no token to keep. If a copy is denied,
check that the account Dosu named in H1 is this one.

## 2. Run the preflight

One script checks everything the account needs, then prints H2, the
environment report, ready to send. Get it at H1's tag (H1 says where), read
it, and run it as the account's admin, in the region the installation will run
in. It only reads; it changes nothing:

```bash
chmod +x ecs-preflight.sh
./ecs-preflight.sh before --region REGION \
  --domain ADX_DOMAIN \
  --dns delegate \
  --workspace-domains example.com \
  --alert-emails sre@example.com \
  --first-admin-email ana@example.com \
  > h2.txt
```

- `--dns`: `zone:ZONE_ID` if a Route 53 hosted zone in this account already
  holds the installation's domain or its parent (Dosu then writes the
  installation's records there), or `delegate` if Dosu should create a zone
  for the installation's domain and you'll delegate to it from the parent
  domain's DNS (step 9), or `dosu` to use the hostname of Dosu's that H1
  offers (`SLUG.cloud.dosu.dev`, such as `acme.cloud.dosu.dev`) as `--domain`:
  Dosu creates its zone in your account and delegates to it from Dosu's own
  DNS, so you touch no DNS at all. Pick `dosu` if you don't want to change
  your DNS now; moving the installation to a domain of yours later means a new
  redirect URI at your identity provider and a certificate, which Dosu does in
  an upgrade.
- `--first-admin-email`: optional. The person who will be the installation's
  first admin, if you know who it is now. The first sign-in then opens to that
  email alone, for seven days from the end of Dosu's app apply (H7 gives the
  closing date), so no one needs to run a job. Leave it out to choose on the
  day (step 10). With Google, it must be in one of the `--workspace-domains`.
- `--ingress internal` if the installation should be reachable only from your
  network (VPN, Direct Connect, Tailscale), on a load balancer with private
  addresses. The default, `external`, is internet-facing.
- `--vpc VPC_ID` if the installation must run in a VPC of yours (a landing
  zone, shared from your network account) instead of one Dosu makes for it.
  The script finds two private subnets in different zones; name them with
  `--private-subnets subnet-…,subnet-…` if it picks the wrong ones.
- `--image-source REGISTRY/dosu-adx`: your copy in this account's ECR (step
  4), which the installation's tasks pull from.

Each check prints `ok`, `warn` or `FAIL`; a failure prints the command that
fixes it where there is one. Fix them and run it again until it ends without
`FAIL` (step 3 says what each check is for). Then give `h2.txt` to your
operator to send to Dosu. It holds IDs only.

## 3. What the preflight checks

| Requirement | Why |
| --- | --- |
| Not signed in as the root user | Root can't assume roles, and shouldn't apply changes. |
| An account dedicated to the installation (a warning) | `dosu-manager` may change EC2, ECS and RDS resources account-wide, where AWS can't scope by name. |
| Nothing named `dosu` yet: the `dosu-manager` role, `dosu-*` secrets (live or scheduled for deletion), the state bucket, the ECS cluster, the RDS instance | The bootstrap and Dosu's stacks create them. A secret scheduled for deletion blocks a new one of the same name for up to 30 days. |
| Fargate On-Demand vCPU quota of 12 or more (20 recommended) | The installation's tasks take about 10 vCPU at their default sizes, and an upgrade starts new tasks before it stops the old. New accounts often start at 6. |
| Room for one more VPC and one Elastic IP | Dosu gives the installation its own VPC, with a NAT gateway. Not checked with `--vpc`. |
| Your VPC and two private subnets in different zones (`--vpc`) | The installation's tasks and RDS run in them, and reach out through your NAT or firewall. |
| The zone holds the domain (`--dns zone:…`) | Dosu validates the certificate and points the domain there. |
| The ECR repository (`--image-source` in your ECR) | The installation's tasks pull from it. |
| Account-wide S3 Block Public Access (reported) | The bootstrap turns it on, unless you set `block_public_s3 = false` because your organization does already. |

**With your own VPC**, the installation's tasks need outbound HTTPS to these,
through your NAT or firewall. Give the list to whoever runs it. (In the VPC
Dosu makes, its own NAT gateway gives them that.)

- `telemetry.dosu.dev`: Dosu's license check and heartbeats. The first-admin
  job won't open sign-in without an answer from it.
- `api.openai.com` and `api.anthropic.com` (or the base URLs you'll use
  instead).
- The identity provider people sign in through. Google:
  `accounts.google.com`, `oauth2.googleapis.com`, `www.googleapis.com`.
  Okta, Microsoft Entra or another OpenID Connect provider: the hosts its
  discovery document (`ISSUER/.well-known/openid-configuration`) names, such
  as your Okta domain or `login.microsoftonline.com`. The auth service and
  the sign-in job reach it, and only at its public https address.
- The image registry: this account's ECR, in the AWS list below. Only step
  4, wherever you run it, reaches Dosu's (`us-west-2`).
- AWS in the region: STS, S3, Secrets Manager, RDS's API, ECS, ECR, CloudWatch
  Logs and Cloud Map's, through NAT or VPC endpoints.

## 4. Verify the image's signature

Every release image is multi-arch (amd64 and arm64) and signed with cosign by
Dosu's release workflow; the signature travels with the image. Check the
digest from H1 before anything runs it:

```bash
IMAGE=961884801455.dkr.ecr.us-west-2.amazonaws.com/dosu-adx   # H1
aws ecr get-login-password --region us-west-2 | cosign login ${IMAGE%%/*} -u AWS --password-stdin
cosign verify $IMAGE@sha256:DIGEST \
  --certificate-identity https://github.com/dosu-ai/dosu-adx/.github/workflows/release.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com > /dev/null && echo verified
```

The identity and issuer are in H1 and in the release's notes on GitHub. A
failure means don't deploy: tell Dosu.

Copy the image and its signature into this account's ECR, in the
installation's region, which the installation's tasks pull from, then verify
the copy. Copy it with `oras`, which brings the signature along: cosign 3
keeps it as an OCI referrer, which `cosign copy` skips.

```bash
REG=ACCOUNT.dkr.ecr.$AWS_REGION.amazonaws.com
aws ecr create-repository --repository-name dosu-adx --image-tag-mutability IMMUTABLE \
  --image-scanning-configuration scanOnPush=true
aws ecr get-login-password | oras login $REG -u AWS --password-stdin
oras copy --recursive $IMAGE@sha256:DIGEST $REG/dosu-adx:VERSION
cosign verify $REG/dosu-adx@sha256:DIGEST --certificate-identity … --certificate-oidc-issuer …
```

The repository's tags are immutable: if a copy stops partway, copy again
to `$REG/dosu-adx@sha256:DIGEST`, which finishes the signature without
rewriting the tag.

The digest stays the same. Repeat this for each release before Dosu upgrades
to it.

## 5. The identity provider's OAuth client

People sign in to the installation with their company accounts, through one
identity provider: Google Workspace, Okta, Microsoft Entra, or any other that
speaks OpenID Connect. You make its OAuth client, so sign-in stays under your
control. Its redirect URI, for every provider, is
`https://ADX_DOMAIN/auth/v1/callback`, exactly.

- **Google Workspace.** In a Google Cloud project you own: Google Auth
  Platform → Audience: user type **Internal** (only your Workspace can use
  it). Then Clients → Create client: application type **Web application**,
  name `Dosu`, with that authorized redirect URI. Send Dosu the client ID.
- **Okta.** In the Okta Admin Console, create an app integration with the
  sign-in method **OIDC - OpenID Connect** and the application type **Web
  Application**, put that URI under Sign-in redirect URIs, and assign the app
  to the people who should use Dosu. Send Dosu your Okta domain and the client
  ID from the app's General tab.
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
  claim. The auth service reads the provider's configuration itself, and
  only at a public `https` address: it refuses an issuer on a private
  network address (10.x, 172.16.x, 192.168.x) or without `https`.

The auth service knows a person by their email address, whichever provider
signs them in. So the provider is trusted for those addresses: connect one
where only your company creates accounts.

What you send Dosu isn't secret. The provider shows the client's secret
when you make it (Microsoft shows the secret's Value once): your operator
keeps it for step 7 and nowhere else.

```text
H4: identity provider for Dosu

Provider: Google Workspace / Okta / Microsoft Entra / another OpenID Connect provider
Client ID:
Okta domain, directory (tenant) ID, or issuer URL: (not for Google)
Sign-in button's name: (another OpenID Connect provider only)
Google Cloud project: (Google only)
Redirect URI: https://ADX_DOMAIN/auth/v1/callback
```

## 6. Apply the bootstrap

One module, `dosu-aws-bootstrap`, makes everything on your side in one apply:

- `dosu-manager`, the role Dosu assumes, with narrow permissions and explicit
  denies;
- a task role and an execution role for each of the installation's workloads,
  and the role of the function that runs its jobs;
- the secrets, empty;
- the bucket for Dosu's OpenTofu state;
- optionally, a KMS key of yours for the installation's data;
- S3 Block Public Access for the whole account.

Its README
(`https://github.com/dosu-ai/byoc/blob/vX.Y.Z/deploy/aws/modules/dosu-aws-bootstrap/README.md`,
at H1's tag) lists exactly what Dosu may and may not do. Give it to whoever
reviews the change.

`$W/bootstrap/main.tf`:

```hcl
terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = ">= 6.19" }
  }
  # backend: wherever you keep your own state
}

provider "aws" {
  region = "REGION"
}

module "dosu" {
  source = "github.com/dosu-ai/byoc//deploy/aws/modules/dosu-aws-bootstrap?ref=vX.Y.Z" # H1's tag

  region        = "REGION"
  dosu_role_arn = "…" # H1
  external_id   = "…" # H1

  # Optional:
  # create_kms_key           = true  # a customer managed key for the installation's data
  # kms_key_arn              = "…"   # or one of yours, instead
  # permissions_boundary_arn = "…"   # if an SCP requires one on new roles
  # block_public_s3          = false # only if your organization sets it already
}

output "bootstrap" {
  value = module.dosu
}
```

```bash
cd $W/bootstrap
tofu init
tofu plan -out=plan.out     # about 65 to add
tofu apply plan.out         # a minute or two
```

**If AWS changes in your account go through CloudFormation**, deploy it as a
stack instead. The template, `deploy/aws/cloudformation/dosu-ecs-bootstrap.yaml`
at H1's tag, is generated from `dosu-aws-bootstrap` and grants exactly the
same. It's too big to send inline, so it goes through any S3 bucket you can
write to (the console does that itself when you upload the file):

```bash
aws cloudformation deploy --stack-name dosu-bootstrap \
  --template-file dosu-ecs-bootstrap.yaml --s3-bucket A_BUCKET_OF_YOURS \
  --capabilities CAPABILITY_NAMED_IAM \
  --parameter-overrides DosuRoleArn=… ExternalId=…
```

It uses AWS managed keys (for your own KMS key, use the module), and can't
turn on S3 Block Public Access for the account: do that yourself if you
want it (step 8 warns while it's off). In step 8, pass `--bootstrap-stack
dosu-bootstrap` instead of `--bootstrap-dir`.

## 7. Fill the provided secrets

Fill the sign-in client's secret from step 5 in Secrets Manager. Dosu adds
the license key after H5.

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
        aws secretsmanager put-secret-value --secret-id "$1" --secret-string "$v" > /dev/null && echo "  set"
        unset v; }
# put dosu-openai-api-key
# put dosu-anthropic-api-key
put dosu-google-client-secret    # or, for any other provider: put dosu-oidc-client-secret
```

`dosu-openai-embedding-api-key` stays
empty unless Dosu asks for a separate embedding key.

## 8. Check it, and send H5

Run the preflight again, after the bootstrap. It checks:

- that the bootstrap is for ECS, in this account and region;
- that the secrets you fill have values (of the two sign-in clients'
  secrets, one);
- that Dosu may assume `dosu-manager` with the external ID;
- whether S3 Block Public Access is on for the account.

It also writes `dosu-bootstrap.json`, the bootstrap's outputs (ARNs and names
only, no secret values), and prints H5:

```bash
ADX_MODEL_KEYS="" ./ecs-preflight.sh after --region REGION --bootstrap-dir $W/bootstrap > h5.txt
```

Add one line to `h5.txt` for step 4, `Image signature: verified for
sha256:…` and `Copied to REGISTRY/dosu-adx@sha256:…`, then
give your operator `h5.txt` and `dosu-bootstrap.json` to send.

Dosu takes it from here. Your next step is step 9 if H6 arrives, otherwise
step 10 when H7 arrives.

## 9. Delegate the domain (only with DNS plan `delegate`)

With `zone:…` or `dosu`, skip this step: there's nothing for you to do.

H6 gives four Route 53 name servers. At the DNS provider for the parent
domain, add four `NS` records named for the installation's subdomain (for
`dosu.example.com` under `example.com`, the name `dosu`), one per name server.
Then:

```bash
dig +short NS ADX_DOMAIN @1.1.1.1     # the four name servers
```

Then tell Dosu: "H6 done: the four name servers answer at 1.1.1.1." Dosu
can't finish the certificate until this answers.

## 10. Make the first admin

H7 says which of the two applies.

**If you named the first admin in H2**, there is nothing to run. By the
date H7 gives (seven days from the end of Dosu's app apply, not from when
you read H7), that person opens `https://ADX_DOMAIN/auth/sign-in` and
signs in with that email. No one else can sign in until they have. After
that date, ask Dosu to open it again.

**If you didn't**, H7 carries one command,
`aws lambda invoke … dosu-job-runner …`. When it arrives, with the person who
will be the first admin at hand, run it as the account's admin. It runs the
installation's first-admin job and waits for it, up to a few minutes:

```bash
aws lambda invoke --region REGION --function-name dosu-job-runner … /dev/stdout   # exactly as in H7
aws logs tail /dosu/first-admin-job --since 15m --region REGION
```

The invoke should return `"exit_code": 0`, and the log should say `licensed
to <customer>` and then that for ten minutes the next account to sign in at
`/auth/sign-in` is the first admin. Within those ten minutes, the person
opens `https://ADX_DOMAIN/auth/sign-in` in a browser and signs in, and must
finish within five minutes of opening it (the sign-in's state expires then).
With Google, use a Workspace account, not `@gmail.com`: its Workspace
becomes the organization, and everyone else in it joins as a member. With
another provider, the organization is named after the email address's
domain, and everyone the provider signs in joins as a member.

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

- **Logs, when Dosu asks.** `dosu-manager` can't read log events, by design.
  If Dosu asks for a job's or service's log (`aws logs tail /dosu/init-job
  --since 1h`, say), read it first, then share what's relevant, never a
  secret. Each workload logs to `/dosu/WORKLOAD`.
- **A support window, when Dosu needs to debug.** Rather than sending logs one
  by one, set `support_window_expires` in your bootstrap to a time at most 7
  days ahead (`"2026-12-12T17:00:00Z"`) and apply: `dosu-manager` may read the
  installation's log groups (`/dosu/*` and the job runner's) until then, and no
  others. The access stops working by itself at that time. Nothing else
  changes: no data or secrets, and live tail, exporting and streaming logs
  stay denied. The CloudFormation template doesn't open a window: use the
  module. Opening one for the first install saves most log requests. Set it
  back to null and apply to close it early; CloudTrail records Dosu's reads.
- **Watch CloudTrail** for `dosu-manager` sessions: each names Dosu's
  operator as its source identity.
- **Each release**: step 4 for the new digest, before Dosu upgrades.
- **A new client secret, with a provider other than Google.** Put it in
  `dosu-oidc-client-secret` (step 7's `put`), then ask Dosu to run the
  sign-in job again: the auth service keeps the secret the job gave it, and
  an apply runs the job only for a new release or other sign-in settings.
- **Revoking Dosu's access:** `dosu_access = false` in `$W/bootstrap` (or
  `DosuAccess=false` on the stack), apply, and "Revoke active sessions" on the
  `dosu-manager` role in IAM to end those already open (an hour at most). The
  installation keeps running.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| The bootstrap fails creating `dosu-*` secrets: `already scheduled for deletion` | An earlier bootstrap's secrets are in their 30-day recovery window. Step 2's preflight says which, and how to restore or remove them. |
| The bootstrap fails on `iam:CreateRole` with a permissions boundary error | An SCP requires a boundary on new roles: set `permissions_boundary_arn`. |
| Dosu says tasks fail with `ResourceInitializationError: unable to pull secrets` | A secret a task reads has no value: step 7, then step 8 again. |
| Dosu says tasks fail with `CannotPullContainerError` | The image isn't in your ECR at that digest: step 4 for H1's digest. |
| Dosu says tasks won't start: `You've reached the limit on the number of vCPUs` | The Fargate quota: step 3's command raises it. |
| The first-admin job fails with `ADX_LICENSE_KEY is empty` | Dosu hasn't written the license key yet (H3). Ask Dosu. |
| `could not reach https://telemetry.dosu.dev/v1/license` | With your own VPC, the tasks have no way out to it: step 3's list. |
| `Dosu does not recognize ADX_LICENSE_KEY, or it was revoked` | Ask Dosu to check the license and write the key again. |
| The invoke says `The job … failed (exit code 1)` | The reason is in the job's log: `aws logs tail /dosu/first-admin-job --since 15m`. |
| `/auth/sign-in` says only the first admin this installation names can sign in first | Someone other than the email named in H2 tried. The named person signs in first, then everyone in the Workspace (with another provider, everyone it signs in) can. To name someone else, ask Dosu to change it. |
| `the organization exists already, so nothing opened` | The first admin already signed in. Admins sign in as usual. |
| `400: OAuth callback with invalid state: token is expired` | More than five minutes between opening `/auth/sign-in` and finishing the provider's sign-in. Start again; if ten minutes have passed since the job, run it again first. |
| "This Google account can't sign in here." | The account isn't in the organization's Workspace (or is `@gmail.com`). |
| "This work or school account can't sign in here." (Microsoft Entra) | The account has no email address in the directory: Microsoft sends none for it, and its sign-in is refused. |
| The login page says sign-in isn't set up yet | No first admin yet: step 10. |
| `ERR_NAME_NOT_RESOLVED` though `dig @1.1.1.1` answers | Your machine cached the name before the record existed (up to 15 minutes). macOS: `sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder`; Chrome: clear `chrome://net-internals/#dns`. |
| `tofu init` can't read `aws login` credentials | OpenTofu doesn't read `login_session` profiles. Use a profile with `credential_process = aws configure export-credentials --profile NAME --format process`. |
