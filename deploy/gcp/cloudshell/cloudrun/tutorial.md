# Dosu on Cloud Run: your bootstrap

<walkthrough-tutorial-duration duration="20"></walkthrough-tutorial-duration>

This applies `dosu-gcp-bootstrap`, your side of your Dosu installation on Cloud
Run, in a project dedicated to it, with **your own credentials**. It creates
the service account the Dosu team deploys through (`dosu-manager`), the
accounts the installation's workloads run as, the image signature policy, and
the bucket for Dosu's state. Nothing here runs as Dosu, and nothing here is
secret.

You need Dosu's kickoff message (H1) at hand, and Owner on the project, plus
`roles/orgpolicy.policyAdmin` on it.

What `dosu-manager` may and may not do is in
`../../modules/dosu-gcp-bootstrap/README.md`, beside this file, at the
release Cloud Shell cloned. Give it to whoever reviews the change.

Click **Start**.

## Sign in and pick the project

Cloud Shell opens a repository that isn't Google's in a temporary
environment, which may not have your credentials. Check:

```sh
gcloud auth list
```

If no account is active, sign in, for `gcloud` and for OpenTofu:

```sh
gcloud auth login --no-launch-browser
gcloud auth application-default login --no-launch-browser
```

Then set the project (the one dedicated to the installation) and region for
the rest of this tutorial:

<walkthrough-project-setup></walkthrough-project-setup>

```sh
export P=<walkthrough-project-id/> R=us-central1
gcloud config set project $P
export GOOGLE_CLOUD_QUOTA_PROJECT=$P   # the Org Policy API needs one
```

Change `R` if the installation runs in another region.

## Install OpenTofu

```sh
TOFU=1.10.7
mkdir -p ~/.local/bin && export PATH=~/.local/bin:$PATH
curl -fsSLo /tmp/tofu.zip https://github.com/opentofu/opentofu/releases/download/v$TOFU/tofu_${TOFU}_linux_amd64.zip
unzip -o -q /tmp/tofu.zip tofu -d ~/.local/bin && tofu version
```

## Check the project

If you haven't run the preflight yet (your guide's step 2), run it now. It
changes nothing, and prints H2, the report to send Dosu:

```sh
../../scripts/cloudrun-preflight.sh before --project $P --region $R \
  --domain ADX_DOMAIN --dns delegate > h2.txt
cat h2.txt
```

Replace `ADX_DOMAIN`, and add the options your guide lists (`--dns`,
`--dosu-customer-id`, `--first-admin-email`, `--workspace-domains`, …).
Fix every `FAIL` and run it again. Note H2's **Invoker access**: the next
step needs it. Send H2, and wait for Dosu's reply that the account you're
signed in as may read its attestor before you apply.

## Fill in the settings

```sh
cp terraform.tfvars.example terraform.tfvars
cloudshell edit terraform.tfvars
```

Fill it from H1 (Dosu's service account and attestor) and H2 (the invoker
access, and CMEK or a Shared VPC subnet if you chose one). Save the file.

## Keep your state

Your bootstrap's state is yours to keep, and this environment's home folder
may not outlive the session, so keep it in a bucket in the project:

```sh
gcloud storage buckets create gs://$P-adx-bootstrap-state --project $P --location $R \
  --uniform-bucket-level-access --public-access-prevention
gcloud storage buckets update gs://$P-adx-bootstrap-state --versioning
tofu init -backend-config="bucket=$P-adx-bootstrap-state"
```

If you keep state elsewhere, change the `backend` block in `main.tf`
instead.

## Plan and apply

```sh
tofu plan -out=plan.out
```

Read the plan: about 80 resources to add, all in `$P`. Then:

```sh
tofu apply plan.out
```

A minute or two. If it stops at "not in permitted organization", your
organization's domain restricted sharing must allow Dosu's customer ID (H1)
first. If setting the Binary Authorization policy fails with `403` on
`binaryauthorization.attestors.list`, Dosu hasn't let this account read its
attestor yet: ask, then apply again. If an org policy step says the API
"requires a quota project", run
the `export GOOGLE_CLOUD_QUOTA_PROJECT` line from the first step and apply
again.

## Send H5

Check what the bootstrap made, and write H5 with its outputs:

```sh
../../scripts/cloudrun-preflight.sh after --project $P --bootstrap-dir . > h5.txt
cat h5.txt
```

If you checked the image's signature (your guide's step 4), add
`Image signature: verified for sha256:…`. Then send `h5.txt` and
`dosu-bootstrap.json` to Dosu. Download them first if this environment is
temporary:

```sh
cloudshell download h5.txt
cloudshell download dosu-bootstrap.json
```

## Done

<walkthrough-conclusion-trophy></walkthrough-conclusion-trophy>

Dosu takes it from here. Your guide says what comes next: delegating the
domain if Dosu sends name servers (H6), then filling your secrets when Dosu
says the platform is up (H3).

To revoke Dosu's access later, set `dosu_access = false` in `terraform.tfvars`
and apply again from this folder, with the same `tofu init` line. The
installation keeps running.
