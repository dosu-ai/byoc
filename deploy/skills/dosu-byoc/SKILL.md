---
name: dosu-byoc
description: Guide customers through reviewing or deploying Dosu in their own AWS account or Google Cloud project on ECS Fargate, EKS, Cloud Run or GKE. Use for BYOC bootstrap, sign-in setup and verification alongside Dosu.
---

# Deploy Dosu in your cloud

Use the customer's choices of runtime, provisioning tool and sign-in provider
independently. For example, “Cloud Run with AWS IAM Identity Center via SAML
for SSO” uses Google Cloud infrastructure and a SAML application. Keep cloud CLI
authentication separate from Dosu sign-in. Ask only for missing or ambiguous
choices when they affect the next step.

For a review, explain the resources and permissions without applying changes.
For deployment, use the customer's credentials on their side only. Prepare
handoff messages for the operator to send. Never request credentials or put
secret values in chat, transcripts, configuration, Git or handoff files.

## Pick one guide

Use a checkout of [dosu-ai/byoc](https://github.com/dosu-ai/byoc) at the tag
from Dosu's kickoff (H1). Resolve links relative to
`deploy/skills/dosu-byoc/SKILL.md` there, even if the skill was installed
separately. Fetch only the selected guide and its references. Match
the image digest, scripts, modules, templates and chart to the same release.

| Target | Customer guide | Image source |
| --- | --- | --- |
| AWS ECS on Fargate, dedicated account | [ECS](../../aws/docs/ecs/byoc/customer-agent.md) | Verify and copy to regional ECR |
| AWS EKS, existing cluster | [EKS](../../aws/docs/eks/byoc/customer-agent.md) | Dosu ECR or a verified mirror |
| Google Cloud Run, dedicated project | [Cloud Run](../../gcp/docs/cloudrun/byoc/customer-agent.md) | Dosu Artifact Registry by default |
| Google GKE, existing cluster | [GKE](../../gcp/docs/gke/byoc/customer-agent.md) | Verify and copy to the project's Artifact Registry |

For a standalone Kubernetes cluster outside these cloud handoffs, follow
the [namespace bootstrap](../../k8s/modules/dosu-k8s-bootstrap/README.md)
and [Helm guide](../../k8s/chart/dosu/README.md) with the chart's generic
values example. Use the [sign-in reference](references/sign-in.md) for
provider settings. Skip the cloud preflight and numbered handoffs.

## Choose how to bootstrap

If the requested combination is unsupported, explain the constraint and
agree on a supported path with the customer before proceeding.

- **Terraform or OpenTofu** works on all four targets. Use the selected
  guide's step 6. Review the plan with the administrator before applying it.
- **CloudFormation** on AWS follows [one change set procedure](../../aws/cloudformation/README.md).
  Create without executing, review with the administrator and execute
  only the approved change set. On EKS also apply the Kubernetes
  module using the stack outputs. The templates use AWS managed keys.
- **Cloud Shell** on Google Cloud runs the guide's OpenTofu tutorial. It
  replaces the local bootstrap. Avoid applying a second time.
- **Argo CD or Flux** on EKS or GKE installs the chart after the bootstrap.
  Agree on pull mode before preflight. Use the local module with
  `pull_mode = true`. The EKS CloudFormation template and GKE Cloud Shell
  tutorial grant push access. Follow the [EKS module](../../aws/modules/dosu-eks-customer/README.md#pull-mode)
  or GKE guide and the [chart instructions](../../k8s/chart/dosu/README.md#installing-with-argo-cd).
  If a check demands endpoint access for Dosu in pull mode, stop and
  coordinate with Dosu. Do not open the control plane to satisfy that check.

## Work through the handoffs

1. Confirm the account or project, region, cluster if applicable, hostname,
   DNS plan, network, alerts and first admin if known. Read the
   [sign-in reference](references/sign-in.md) for the selected provider's
   preflight options. For an existing installation, check the account
   impact there before changing providers.
2. Follow steps 1–4 of the selected guide. Resolve preflight failures.
   Stop on a signature or digest mismatch. When using a copy, rerun the
   check with its image source so the environment report (H2) names it.
3. Prepare the provider settings (H4) from the shared reference, then
   follow the chosen bootstrap path. Dosu handles the platform, license
   and app stacks. The customer handles chart delivery in pull mode.
4. Follow the guide's order for secrets and bootstrap outputs.
   **AWS** creates empty secrets at bootstrap. Fill required values before
   the `after` check (H5). On **Google Cloud**, send H5 first. Wait for Dosu
   to create the secrets and install the license (H3), then fill required
   values and run the `secrets` check. Use the selected sign-in and model
   settings for that check. Send reports only after successful checks.
5. Delegate DNS only if requested. For pull mode, wait for Dosu's chart
   values and verify the sync. When Dosu signals readiness (H7), verify
   sign-in and admin access with the intended person before reporting H8.
   Wait for Dosu's final checks (H9).
