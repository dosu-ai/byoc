# ADX's Helm chart

ADX on any Kubernetes cluster (1.30 or newer; CI installs it on 1.35, 1.36
and 1.37), from the same image the all-in-one container, ECS and Cloud Run
run. Each process is its own workload, held to its own identity by
`adx-k8s-bootstrap`. Apply that module to the namespace first: it creates the
namespace, ServiceAccounts, Roles and admission policies this chart runs
under. The chart creates none of them, and holds no secret values.

| Workload | Kind | Replicas | Port |
|---|---|---|---|
| gateway (Caddy: routing, the `/seshi/v1/sql` and dot-segment 403s, headers) | Deployment + HPA | 2..4 | 8080, metrics 9180 |
| dashboard | Deployment + HPA | 1..3 | 3000 |
| api | Deployment + HPA | 1..3 | 7001 |
| auth (GoTrue) | Deployment + HPA | 1..3 | 9999 |
| worker (DBOS) | Deployment, `Recreate` | 1 | none |
| seshi (`--roles api`) | Deployment + HPA | 1..3 | 7200 |
| seshi-worker (`--roles worker`) | StatefulSet: never two | 1 | 7200 |
| init, migrate | `pre-install`/`pre-upgrade` hooks, in that order | | |
| seshi-tokens | Job, named for what it runs | | |
| first-admin | suspended CronJob, run by hand | | |

## Secrets

Pods read two Secrets: `adx-secrets` (everything but seshi's tokens) and
`adx-seshi-tokens`. `secrets.provider` says how they are filled:

- `kubernetes`: create `adx-secrets` with what only you can give
  (`POSTGRES_PASSWORD`, `OPENAI_API_KEY`, `ANTHROPIC_API_KEY`,
  `ADX_LICENSE_KEY`, `GOOGLE_CLIENT_SECRET`, and `OPENAI_EMBEDDING_API_KEY`
  with `separateEmbeddingKey`). The init job adds the generated keys and the
  seshi-tokens job makes `adx-seshi-tokens`. Needs
  `database.passwordMode: provided`.
- `external-secrets`: the External Secrets Operator copies both from your
  cloud's secret store, through the bootstrap's SecretStore `adx`. The jobs
  write the store and ask the operator to sync. `secrets.externalSecrets.names`
  lists every secret's name there (the cloud bootstrap's outputs).

The api and worker wait for `adx-seshi-tokens`: the kubelet retries until the
seshi-tokens job has made it.

## Installing

Dosu installs as `adx-manager`, which can't write Secrets, so Helm keeps its
records in ConfigMaps:

```sh
# From a checkout of dosu-ai/byoc at the release's tag.
HELM_DRIVER=configmap helm upgrade --install adx deploy/k8s/chart/adx \
  -n adx -f values.yaml --wait --wait-for-jobs --timeout 20m
```

`examples/values-eks.yaml` (RDS, Secrets Manager, Pod Identity, the AWS Load
Balancer Controller), `examples/values-gke.yaml` (Cloud SQL, Secret Manager,
Workload Identity, a GKE Gateway the chart makes, with its policies as
`extraObjects`) and `examples/values-generic.yaml` (your own Postgres,
Kubernetes Secrets, S3-compatible storage) show each setting in use. Then,
once, let the next Google sign-in become the first admin:

```sh
kubectl -n adx create job --from=cronjob/adx-first-admin adx-first-admin-$(date +%s)
```

## Installing with Argo CD

In the cloud bootstrap's pull mode (`gke.pull_mode`, or `eks.pull_mode` on
AWS) your own Argo CD or Flux installs the chart and Dosu gets no access to
the cluster. Apply `adx-k8s-bootstrap` and the stacks as usual: on GKE and EKS
the app stack then installs nothing and outputs `chart_values`, the values it would
have installed with (without `app.kubernetes.values`, which go in your own
values file; with Kubernetes Secrets there are none). Each release puts the
chart in the public mirror, [dosu-ai/byoc](https://github.com/dosu-ai/byoc),
at `deploy/k8s/chart/adx` under the release's tag. Commit the values to your
GitOps repository and point an Application at both:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: adx
  namespace: argocd
spec:
  project: default
  destination:
    server: https://kubernetes.default.svc
    namespace: adx            # adx-k8s-bootstrap's; don't let Argo CD create it
  sources:
    - repoURL: https://github.com/dosu-ai/byoc
      targetRevision: v0.20.3   # the release, with the same image.digest
      path: deploy/k8s/chart/adx
      helm:
        releaseName: adx
        valueFiles:
          - $values/adx/chart-values.yaml  # the app stack's chart_values
          - $values/adx/overrides.yaml     # yours: replicas, resources, nodeSelector
    - repoURL: https://github.com/you/your-gitops
      targetRevision: main
      ref: values
  syncPolicy:
    automated: { prune: true, selfHeal: true }
```

What to know:

- Argo CD runs Helm's hooks as its own: the ExternalSecrets, `adx-init` and
  `adx-migrate` are PreSync hooks, in that order (hook weights become waves),
  and `adx-first-admin-named` is PostSync. Argo CD runs PreSync hooks on
  every sync, self-heal included: both jobs change nothing that exists.
  `adx-seshi-tokens-*` is a Sync hook, so Argo CD doesn't flag it Missing
  when its TTL removes it; it too runs on every sync, and makes only the
  tokens `adx-seshi-tokens` lacks.
- No secret goes in Git. On GKE and EKS the External Secrets Operator copies
  them from the cloud's store, where Dosu writes `ADX_LICENSE_KEY`. With
  `secrets.provider: kubernetes`, create `adx-secrets` out of band, or with
  your own sealed-secrets or SOPS tooling.
- A release is two things that move together: the mirror's tag and
  `image.digest` (the admission policies admit images only by digest).
  Dosu's upgrades reach the cluster only when you commit both, and a
  `HELM_DRIVER`, `--wait` or `--timeout` setting has no Argo CD equivalent:
  the Application's health is the readiness of every workload.
- Argo CD calls an HPA Degraded while it can't read metrics, and so the
  whole Application. GKE runs metrics-server; on EKS add it
  (`aws eks create-addon --cluster-name CLUSTER --addon-name metrics-server`);
  elsewhere, install it.
- Argo CD's application controller creates the pods' owners, so
  `adx-k8s-bootstrap`'s admission policies hold it as they hold Helm. To
  hold it to `adx-manager`'s Role as well, give the bootstrap
  `manager_user = "system:serviceaccount:argocd:argocd-application-controller"`
  and run that controller without cluster-wide rights.
- On GKE, Argo CD can run in ADX's cluster while the project has no Binary
  Authorization policy of the bootstrap's (`binauthz_policy = false`, as the
  GKE guides set it). With the policy on, only images Dosu signed run
  anywhere in the cluster, Argo CD's included.

On EKS:

- Nothing of ADX's holds images cluster-wide, so Argo CD can run in ADX's
  cluster: `adx-k8s-bootstrap`'s admission policies bind to ADX's namespace
  alone, and EKS has no Binary Authorization. A policy engine of your own
  (Kyverno, Gatekeeper, a Sigstore policy controller) must admit Argo CD's
  images and ADX's `image.repository`.
- The identities need nothing from Argo CD. `adx-aws-bootstrap` makes the
  Pod Identity associations for `adx-seshi`, `adx-seshi-worker` and
  `adx-migrate`, and `adx-k8s-bootstrap` makes those ServiceAccounts and
  `adx-secrets` (annotated for IRSA): the chart makes no ServiceAccount, so
  Argo CD never prunes or changes one. The External Secrets Operator reads
  Secrets Manager as `adx-secrets`, so pull mode with External Secrets needs
  the bootstrap's `eks.oidc_provider_arn` (or
  `external_secrets_controller_role_arn`) as push mode does.
- Images come from a private ECR repository by the nodes' role, with no
  pull secret: Dosu's (its account grants yours pull access) or your own
  copy (`cosign copy` each release, then set `app.image_registry` and
  `app.image_name` before you take `chart_values`). Either way the node role
  needs `AmazonEC2ContainerRegistryPullOnly` (or `ReadOnly`), private nodes
  need a NAT or the `ecr.api`, `ecr.dkr` and `s3` VPC endpoints, and
  `adx-k8s-bootstrap`'s `image_repository` must be the same repository. Argo
  CD reads the chart from the public mirror and needs no credentials.
- The app stack points the domain at the load balancer and adds its alarms
  only once the AWS Load Balancer Controller has made it from the chart's
  Ingress, so after Argo CD's first sync: apply the app stack again then (a
  later upgrade's apply does it too). Until then `kubectl -n adx get ingress
  adx` shows the load balancer's name.

`deploy/k8s/tests/chart-argocd/chart_argocd.sh` installs the chart this way
on kind.

## Testing

`deploy/k8s/tests/chart-kind/chart_kind.sh` installs the chart on kind as
`adx-manager`, behind the bootstrap in `deny` mode, with Postgres and RustFS,
and checks that the jobs make the Secrets, every workload gets ready, and the
gateway routes and refuses as it should. CI (`deploy-k8s.yml`) runs it on
each supported minor.
