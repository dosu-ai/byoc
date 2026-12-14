# dosu-k8s-bootstrap

You apply this module once, with cluster-admin, to the Kubernetes cluster your
Dosu installation will run in. It creates the installation's namespace and
ServiceAccounts, binds the deploy identity of Dosu (the team), `dosu-manager`,
to a Role limited to that namespace, and adds the admission policies that hold
every workload of the installation to its own identity, command, image and
secrets. Dosu then installs and upgrades the Helm chart
(`deploy/k8s/chart/dosu`) as `dosu-manager` and can change none of this. It
works on any conformant cluster, Kubernetes 1.30 or later. The cloud's own
bootstrap (`runtime = "eks"` in `dosu-aws-bootstrap`, or `runtime = "gke"` in
`dosu-gcp-bootstrap`) maps `dosu-manager` into the cluster and gives the
workloads their cloud identities.

## Apply

```hcl
module "adx_k8s_bootstrap" {
  source = "github.com/dosu-ai/byoc//deploy/k8s/modules/dosu-k8s-bootstrap?ref=vX.Y.Z"

  # Optional
  # namespace        = "dosu"
  # secrets_provider = "external-secrets" # with secret_store_provider, from your cloud's bootstrap
  # admission_mode   = "deny"             # after a release in warn mode
  # manager_group    = null               # pull mode: your Argo CD or Flux installs the chart
  # eks_auto_mode_ingress_class = true    # EKS Auto Mode: the IngressClass alb it doesn't make
  # manager_user     = "dosu-manager@PROJECT.iam.gserviceaccount.com" # GKE, with manager_group = null
}

provider "kubernetes" {
  config_path    = "~/.kube/config"
  config_context = "…"
}
```

The policies and the SecretStore are `kubernetes_manifest` resources, which
need the cluster at plan time. With `external-secrets`, install the External
Secrets Operator first.

On EKS Auto Mode, `eks_auto_mode_ingress_class = true` creates the
IngressClass `alb` for its built-in load balancer controller
(`eks.amazonaws.com/alb`), with an internet-facing `IngressClassParams`.
Auto Mode makes none, and without it the chart's Ingress gets no load
balancer. With the AWS Load Balancer Controller, leave it off: that
controller's chart makes the class.

## What Dosu gets

`dosu-manager` (the group `dosu:manager` on EKS, its email as `manager_user` on
GKE) may, in the installation's namespace only:

- manage Deployments, StatefulSets, Jobs, CronJobs, Services, ConfigMaps,
  PersistentVolumeClaims, Ingresses, NetworkPolicies, PodDisruptionBudgets
  and HorizontalPodAutoscalers; HTTPRoutes and Gateways (`gateway_api`), what
  `extra_manager_rules` names (GKE's Gateway policies, say), ExternalSecrets
  (`external-secrets`), PrometheusRules and ServiceMonitors
  (`prometheus_operator`);
- read pods, events and endpoints, and restart workloads with a rollout
  restart.

It may never:

- touch Secrets: in Kubernetes, listing a Secret returns its value;
- create or change ServiceAccounts, their tokens, Roles or RoleBindings, or
  bind, escalate or impersonate;
- exec into, attach to, port-forward to or proxy to a pod, add ephemeral
  containers, or read pod logs;
- delete a pod (deleting the session store's `seshi-worker` pod on a node that
  stopped answering is the one way to get two writers on its index);
- touch anything cluster-scoped: namespaces, nodes, volumes, CRDs, webhooks,
  admission policies.

## The admission policies

Kubernetes RBAC can only grant, so the deny side is Pod Security
`restricted` on the namespace plus ValidatingAdmissionPolicies. They check
every pod and pod template in the namespace, whoever creates it:

- Each pod is one of the installation's workloads (its
  `app.kubernetes.io/component` label), runs as that workload's
  ServiceAccount, and runs that workload's entrypoint
  (`/opt/adx/image/run/<component>`) with no arguments, in a single container.
- Images come from `image_repository`, pinned by digest.
- A pod reads only the Secret keys its workload may (the table in
  `main.tf`), never `envFrom`, and none of the variables that load code
  (`PYTHONPATH`, `LD_PRELOAD`, `NODE_OPTIONS` and the like).
- Volumes are `emptyDir`, the installation's ConfigMaps, the `dosu-data` claim,
  the `dosu-secrets` keys a workload may mount as files (the session store's
  sealing key), a ServiceAccount token for the two jobs that write secrets,
  and the token EKS Pod Identity (or IRSA) adds to a pod with an IAM role,
  which only its audience accepts (`cloud_token_audiences`).
- No ServiceAccount token Secrets, and in `external-secrets` mode,
  ExternalSecrets read only through the `dosu` SecretStore and write only the
  installation's two Secrets.

`admission_mode` starts at `warn`: a pod that breaks a rule is admitted, with
a warning and an audit log entry. After an upgrade with no warnings, set it to
`deny`. A service mesh that injects sidecars (Istio, Linkerd) breaks the
one-container rule, so its injection must be off in the installation's
namespace.

They keep an operator from running ad-hoc code as an identity that can read
data, and keep a compromised deploy path from running a foreign image. They
don't protect against a malicious Dosu release: the contract, and your
Kubernetes audit log, which records `dosu-manager`'s every call, do.

## Secrets

The chart reads two Secrets in the namespace. Their keys are the variable
names in the cloud bootstraps' secret lists:

- `dosu-secrets`: everything except the session store's tokens.
- `dosu-seshi-tokens`: `ADX_SESHI_ADMIN_TOKEN`, `ADX_SESHI_SERVICE_TOKEN` and
  `ADX_SESHI_SQL_TOKEN`.

With `secrets_provider = "kubernetes"` (the default), the init job generates
what is generated and the `seshi-tokens` job mints the session store's tokens,
creating each Secret if it isn't there. The module never creates them, so no
value enters your Terraform state. Put the keys you provide
(`ADX_LICENSE_KEY`, `OPENAI_API_KEY`, `ANTHROPIC_API_KEY`,
`GOOGLE_CLIENT_SECRET` or, when people sign in through another OpenID Connect
provider, `OIDC_CLIENT_SECRET`, and `POSTGRES_PASSWORD` for a database of your
own) in `dosu-secrets` yourself:

```bash
kubectl -n dosu create secret generic dosu-secrets \
  --from-literal=ADX_LICENSE_KEY=… --from-literal=OPENAI_API_KEY=… \
  --from-literal=ANTHROPIC_API_KEY=… --from-literal=GOOGLE_CLIENT_SECRET=…
```

With `secrets_provider = "external-secrets"`, your cloud's secret store stays
the system of record, as on ECS and Cloud Run, and the operator copies it
into the two Secrets through the `dosu` SecretStore, as the `dosu-secrets`
ServiceAccount.

## Tests

`tests/` runs against a mocked provider (`tofu test`). CI also applies the
module to a kind cluster (`deploy/k8s/tests/bootstrap-kind`) and checks
`dosu-manager`'s access with `kubectl auth can-i` and the policies with server
dry runs (`deploy/k8s/tests/bootstrap_kind.py`).
