# ADX deployment: your side

What you apply, with your own credentials, to run Dosu's ADX in your cloud,
at ADX v0.18.0. Dosu publishes it from its own repository at each
release; changes made here are replaced at the next one.

**On ECS**, in an AWS account dedicated to ADX:

- [deploy/aws/docs/ecs/byoc/customer-agent.md](deploy/aws/docs/ecs/byoc/customer-agent.md):
  the guide for your coding agent.
- [deploy/aws/modules/adx-aws-bootstrap](deploy/aws/modules/adx-aws-bootstrap):
  the one module you apply. Its README says exactly what Dosu may and may
  not do in your account.
- [deploy/aws/scripts/ecs-preflight.sh](deploy/aws/scripts/ecs-preflight.sh):
  checks your account before and after, and writes your messages to Dosu.

**On EKS**, in your cluster:

- [deploy/aws/docs/eks/byoc/customer-agent.md](deploy/aws/docs/eks/byoc/customer-agent.md):
  the guide for your coding agent.
- [deploy/aws/modules/adx-eks-customer](deploy/aws/modules/adx-eks-customer):
  the one module you apply on EKS. It wraps
  [adx-aws-bootstrap](deploy/aws/modules/adx-aws-bootstrap), whose README
  says exactly what Dosu may and may not do in your account, and
  [adx-k8s-bootstrap](deploy/k8s/modules/adx-k8s-bootstrap).
- [deploy/aws/scripts/eks-preflight.sh](deploy/aws/scripts/eks-preflight.sh):
  checks your cluster before and after, and writes your messages to Dosu.
- [deploy/gcp/docs/gke/byoc/customer-agent.md](deploy/gcp/docs/gke/byoc/customer-agent.md):
  the guide for your coding agent, for ADX in your GKE cluster.
- [deploy/gcp/modules/adx-gke-customer](deploy/gcp/modules/adx-gke-customer):
  the one module you apply on GKE. It wraps
  [adx-gcp-bootstrap](deploy/gcp/modules/adx-gcp-bootstrap), whose README
  says exactly what Dosu may and may not do in your project, and
  [adx-k8s-bootstrap](deploy/k8s/modules/adx-k8s-bootstrap).
- [deploy/gcp/cloudshell/gke](deploy/gcp/cloudshell/gke/tutorial.md): the
  same apply from Cloud Shell, with nothing to install:
  [open it](https://shell.cloud.google.com/cloudshell/editor?cloudshell_git_repo=https://github.com/dosu-ai/byoc&cloudshell_git_branch=v0.18.0&cloudshell_workspace=deploy/gcp/cloudshell/gke&cloudshell_tutorial=tutorial.md).
- [deploy/gcp/scripts/gke-preflight.sh](deploy/gcp/scripts/gke-preflight.sh):
  checks your GKE cluster and project before and after, and writes your
  messages to Dosu.
- [deploy/gcp/docs/cloudrun/byoc/customer-agent.md](deploy/gcp/docs/cloudrun/byoc/customer-agent.md):
  the guide for your coding agent, for ADX on Cloud Run in your Google Cloud
  project.
- [deploy/gcp/modules/adx-gcp-bootstrap](deploy/gcp/modules/adx-gcp-bootstrap):
  the one module you apply on Cloud Run. Its README says exactly what Dosu
  may and may not do in your project.
- [deploy/gcp/cloudshell/cloudrun](deploy/gcp/cloudshell/cloudrun/tutorial.md):
  the same bootstrap in Cloud Shell, with a tutorial:
  [open it in Cloud Shell](https://shell.cloud.google.com/cloudshell/editor?cloudshell_git_repo=https://github.com/dosu-ai/byoc&cloudshell_git_branch=v0.18.0&cloudshell_workspace=deploy/gcp/cloudshell/cloudrun&cloudshell_tutorial=tutorial.md).
- [deploy/gcp/scripts/cloudrun-preflight.sh](deploy/gcp/scripts/cloudrun-preflight.sh):
  checks your project before and after, and writes your messages to Dosu.

[deploy/aws/cloudformation](deploy/aws/cloudformation/README.md) has
adx-aws-bootstrap as a CloudFormation stack instead, for either, generated
from the module.

Pin modules to this release's tag, adx-aws-bootstrap for ECS or
adx-eks-customer for EKS:

```hcl
source = "github.com/dosu-ai/byoc//deploy/aws/modules/adx-aws-bootstrap?ref=v0.18.0"
source = "github.com/dosu-ai/byoc//deploy/aws/modules/adx-eks-customer?ref=v0.18.0"
source = "github.com/dosu-ai/byoc//deploy/gcp/modules/adx-gke-customer?ref=v0.18.0"
source = "github.com/dosu-ai/byoc//deploy/gcp/modules/adx-gcp-bootstrap?ref=v0.18.0"
```

The image is ghcr.io/dosu-ai/dosu-adx:0.18.0, signed with cosign:

```bash
cosign verify ghcr.io/dosu-ai/dosu-adx@sha256:… \
  --certificate-identity https://github.com/dosu-ai/dosu-adx/.github/workflows/release.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

Copyright 2026 Dosu, Inc. Licensed under the
[Apache License 2.0](LICENSE); see [NOTICE](NOTICE).
