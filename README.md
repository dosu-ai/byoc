# Dosu BYOC Customer Resources

Everything you need to run Dosu in your own cloud account (Bring Your Own
Cloud). You apply these modules and scripts with your own credentials, so you
stay in control of what Dosu can access.

This repository matches **Dosu v0.47.0**. Dosu publishes it automatically
with each release, so please don't open pull requests here: any changes would
be replaced by the next release. If something looks wrong or you need help,
contact your Dosu team.

## Get started

Pick the platform you run on. Each one has three pieces:

1. **A setup guide** written for you and your coding agent, which walks
   through the deployment step by step.
2. **One Terraform module** to apply. Its README spells out exactly what Dosu
   may and may not do in your account or project.
3. **A preflight script** that checks your environment before and after you
   apply, and writes up the details to send back to Dosu.

### AWS: Amazon ECS

Runs Dosu in an AWS account dedicated to it.

- Guide: [deploy/aws/docs/ecs/byoc/customer-agent.md](deploy/aws/docs/ecs/byoc/customer-agent.md)
- Module: [dosu-aws-bootstrap](deploy/aws/modules/dosu-aws-bootstrap)
- Preflight: [deploy/aws/scripts/ecs-preflight.sh](deploy/aws/scripts/ecs-preflight.sh)

### AWS: Amazon EKS

Runs Dosu in your existing EKS cluster.

- Guide: [deploy/aws/docs/eks/byoc/customer-agent.md](deploy/aws/docs/eks/byoc/customer-agent.md)
- Module: [dosu-eks-customer](deploy/aws/modules/dosu-eks-customer), which
  combines [dosu-aws-bootstrap](deploy/aws/modules/dosu-aws-bootstrap) (AWS
  access) and [dosu-k8s-bootstrap](deploy/k8s/modules/dosu-k8s-bootstrap)
  (cluster access)
- Preflight: [deploy/aws/scripts/eks-preflight.sh](deploy/aws/scripts/eks-preflight.sh)

### Google Cloud: GKE

Runs Dosu in your existing GKE cluster.

- Guide: [deploy/gcp/docs/gke/byoc/customer-agent.md](deploy/gcp/docs/gke/byoc/customer-agent.md)
- Module: [dosu-gke-customer](deploy/gcp/modules/dosu-gke-customer), which
  combines [dosu-gcp-bootstrap](deploy/gcp/modules/dosu-gcp-bootstrap) (project
  access) and [dosu-k8s-bootstrap](deploy/k8s/modules/dosu-k8s-bootstrap)
  (cluster access)
- Preflight: [deploy/gcp/scripts/gke-preflight.sh](deploy/gcp/scripts/gke-preflight.sh)
- No local tools? [Open the GKE setup in Cloud Shell](https://shell.cloud.google.com/cloudshell/editor?cloudshell_git_repo=https://github.com/dosu-ai/byoc&cloudshell_git_branch=v0.47.0&cloudshell_workspace=deploy/gcp/cloudshell/gke&cloudshell_tutorial=tutorial.md)
  ([tutorial](deploy/gcp/cloudshell/gke/tutorial.md))

### Google Cloud: Cloud Run

Runs Dosu on Cloud Run in your Google Cloud project.

- Guide: [deploy/gcp/docs/cloudrun/byoc/customer-agent.md](deploy/gcp/docs/cloudrun/byoc/customer-agent.md)
- Module: [dosu-gcp-bootstrap](deploy/gcp/modules/dosu-gcp-bootstrap)
- Preflight: [deploy/gcp/scripts/cloudrun-preflight.sh](deploy/gcp/scripts/cloudrun-preflight.sh)
- No local tools? [Open the Cloud Run setup in Cloud Shell](https://shell.cloud.google.com/cloudshell/editor?cloudshell_git_repo=https://github.com/dosu-ai/byoc&cloudshell_git_branch=v0.47.0&cloudshell_workspace=deploy/gcp/cloudshell/cloudrun&cloudshell_tutorial=tutorial.md)
  ([tutorial](deploy/gcp/cloudshell/cloudrun/tutorial.md))

## Other ways to deploy

- **CloudFormation (AWS).** If your AWS changes go through CloudFormation
  instead of Terraform, [deploy/aws/cloudformation](deploy/aws/cloudformation/README.md)
  has dosu-aws-bootstrap as a stack for ECS or EKS. It is generated from the
  module, so it grants exactly the same access.
- **Argo CD or Flux (EKS and GKE).** To install Dosu with your own GitOps
  tooling, use the Helm chart in [deploy/k8s/chart/dosu](deploy/k8s/chart/dosu/README.md)
  (see "Installing with Argo CD" in its README).

## Pin to this release

Reference the module for your platform at this release's tag:

```hcl
# AWS: ECS
source = "github.com/dosu-ai/byoc//deploy/aws/modules/dosu-aws-bootstrap?ref=v0.47.0"
# AWS: EKS
source = "github.com/dosu-ai/byoc//deploy/aws/modules/dosu-eks-customer?ref=v0.47.0"
# Google Cloud: GKE
source = "github.com/dosu-ai/byoc//deploy/gcp/modules/dosu-gke-customer?ref=v0.47.0"
# Google Cloud: Cloud Run
source = "github.com/dosu-ai/byoc//deploy/gcp/modules/dosu-gcp-bootstrap?ref=v0.47.0"
```

## Verify the image

The Dosu image for this release is `ghcr.io/dosu-ai/dosu-adx:0.47.0`. It is
signed with cosign, so you can confirm it was built by Dosu's release
workflow:

```bash
cosign verify ghcr.io/dosu-ai/dosu-adx@sha256:… \
  --certificate-identity https://github.com/dosu-ai/dosu-adx/.github/workflows/release.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

## License

Copyright 2026 Dosu, Inc. Licensed under the
[Apache License 2.0](LICENSE); see [NOTICE](NOTICE).
