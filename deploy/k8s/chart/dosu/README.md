# Dosu's Helm chart

Dosu on any Kubernetes cluster (1.30 or newer; CI installs it on 1.35, 1.36
and 1.37), from the same image the all-in-one container, ECS and Cloud Run
run. Each process is its own workload, held to its own identity by
`dosu-k8s-bootstrap`. Apply that module to the namespace first: it creates the
namespace, ServiceAccounts, Roles and admission policies this chart runs
under. The chart creates none of them, and holds no secret values.

| Workload | Kind | Replicas | Port |
|---|---|---|---|
| gateway (Caddy: routing, the `/seshi/v1/sql` and dot-segment 403s, headers) | Deployment + HPA | 2..4 | 8080, metrics 9180 |
| dashboard | Deployment + HPA | 1..3 | 3000 |
| api | Deployment + HPA | 1..3 | 7001 |
| auth (GoTrue) | Deployment + HPA | 1..3 | 9999 |
| worker (DBOS) | Deployment, `Recreate` | 1 | none |
| seshi, the session store (`--roles api`) | Deployment + HPA | 1..3 | 7200 |
| seshi-worker, the session store's worker (`--roles worker`) | StatefulSet: never two | 1 | 7200 |
| init, the ExternalSecrets, migrate | `pre-install`/`pre-upgrade` hooks, in that order | | |
| seshi-tokens | Job, named for what it runs | | |
| first-admin | suspended CronJob, run by hand | | |

## Secrets

Pods read two Secrets: `dosu-secrets` (everything but the session store's
tokens) and `dosu-seshi-tokens`. `secrets.provider` says how they are filled:

- `kubernetes`: create `dosu-secrets` with what only you can give
  (`POSTGRES_PASSWORD`, `ADX_LICENSE_KEY`, `GOOGLE_CLIENT_SECRET` or, with
  `oidc`, `OIDC_CLIENT_SECRET`, the model keys in `llm.apiKeys`, and
  `OPENAI_EMBEDDING_API_KEY` with `separateEmbeddingKey`). The init job adds
  the generated keys and the `seshi-tokens` job makes `dosu-seshi-tokens`.
  Needs `database.passwordMode: provided`.
- `external-secrets`: the External Secrets Operator copies both from your
  cloud's secret store, through the bootstrap's SecretStore `dosu`. The jobs
  write the store and ask the operator to sync. `secrets.externalSecrets.names`
  lists every secret's name there (the cloud bootstrap's outputs).

The api and worker wait for `dosu-seshi-tokens`: the kubelet retries until the
`seshi-tokens` job has made it.

## Model providers

By default the api and worker call OpenAI and Anthropic with
`OPENAI_API_KEY` and `ANTHROPIC_API_KEY`. `llm` picks another provider:

```yaml
llm:
  provider: bedrock      # or vertex, azure, openrouter
  apiKeys: []            # Bedrock and Vertex sign in as the pod's identity
```

- **Bedrock**: set the AWS bootstrap's `bedrock_access`, which gives
  `dosu-api` and `dosu-worker` an EKS Pod Identity role that may call the
  models (in `cloudRegion`). Request access to the models in the Bedrock console.
- **Vertex AI**: set the GCP bootstrap's `vertex_ai_access` (on GKE it gives
  `dosu-api` and `dosu-worker` Workload Identity accounts; pass its
  `service_account_annotations` on to dosu-k8s-bootstrap), and
  `GOOGLE_CLOUD_PROJECT` (and `GOOGLE_CLOUD_LOCATION`, default `global`) in
  `env`. Enable Claude and OpenAI's models in Model Garden.
- **Azure AI Foundry**: `AZURE_AI_FOUNDRY_ENDPOINT` and
  `AZURE_AI_FOUNDRY_DEPLOYMENTS` in `env`, and either
  `AZURE_AI_FOUNDRY_API_KEY` in `apiKeys` or Azure Workload Identity
  (`azureWorkloadIdentity: true`, with the managed identity's client ID as
  the `azure.workload.identity/client-id` annotation of `api` and `worker` in
  dosu-k8s-bootstrap's `service_account_annotations`; its default
  `cloud_token_audiences` already allow Azure's token).
- **OpenRouter**: `apiKeys: [OPENROUTER_API_KEY]`.

`claudeProvider` and `gptProvider` set one model family's provider, and
`embeddingProvider` and `embeddingModel` the embeddings'. Keys left out of
`apiKeys` are neither read nor needed in your secret store. On AWS and GCP,
add `OPENROUTER_API_KEY` or `AZURE_AI_FOUNDRY_API_KEY` to `extra_secrets`
(dosu-aws-bootstrap's, or the GCP base module's) first. The ecs and cloudrun
modules take the same settings as their `llm` variable.

## Sign-in

People sign in through one identity provider. `googleClientId` is a Google
Workspace OAuth client, whose secret is `GOOGLE_CLIENT_SECRET`. `oidc` names
Okta, Microsoft Entra or any other OpenID Connect provider instead, whose
client's secret is `OIDC_CLIENT_SECRET`: a job gives it to the auth service
after each install and upgrade. Either client's redirect URI is
`<url>/auth/v1/callback`. `oidc.provider: saml` names a SAML 2.0 provider
such as AWS IAM Identity Center: it has no client, `oidc.issuer` is its SAML
metadata URL, and it is given the ACS URL `<url>/auth/v1/sso/saml/acs` and
the audience `<url>/auth/v1/sso/saml/metadata`. The init job then makes the
key the auth service signs with, `GOTRUE_SAML_PRIVATE_KEY`, which an
external store needs a secret for (the bootstraps make it). Apply
dosu-k8s-bootstrap again before switching to `saml`: its admission policies
let the auth pods read that key only from this version on. The auth service reads an OpenID Connect provider's
discovery document, so it has to reach the provider at a public https address.
Change the provider with `--wait`, as under Installing: the job has to reach
the auth service's new pods.

After you change `OIDC_CLIENT_SECRET` (and, with `external-secrets`, once the
operator has copied it into `dosu-secrets`), run the job again:

```sh
kubectl -n dosu create job --from=cronjob/dosu-sign-in dosu-sign-in-$(date +%s)
```

## Installing

Dosu installs as `dosu-manager`, which can't write Secrets, so Helm keeps its
records in ConfigMaps:

```sh
# From a checkout of dosu-ai/byoc at the release's tag.
HELM_DRIVER=configmap helm upgrade --install dosu deploy/k8s/chart/dosu \
  -n dosu -f values.yaml --wait --wait-for-jobs --timeout 20m
```

An installation made before the rename to `dosu` keeps its release and
names: install it as `adx`, with `name: adx` in its values.

`examples/values-eks.yaml` (RDS, Secrets Manager, Pod Identity, the AWS Load
Balancer Controller), `examples/values-gke.yaml` (Cloud SQL, Secret Manager,
Workload Identity, a GKE Gateway the chart makes, with its policies as
`extraObjects`) and `examples/values-generic.yaml` (your own Postgres,
Kubernetes Secrets, S3-compatible storage) show each setting in use. Then,
once, let the next sign-in become the first admin:

```sh
kubectl -n dosu create job --from=cronjob/dosu-first-admin dosu-first-admin-$(date +%s)
```

## Installing with Argo CD

In the cloud bootstrap's pull mode (`gke.pull_mode`, or `eks.pull_mode` on
AWS) your own Argo CD or Flux installs the chart and Dosu gets no access to
the cluster. Apply `dosu-k8s-bootstrap` and the stacks as usual: on GKE and EKS
the app stack then installs nothing and outputs `chart_values`, the values it would
have installed with (without `app.kubernetes.values`, which go in your own
values file; with Kubernetes Secrets there are none). Each release puts the
chart in the public mirror, [dosu-ai/byoc](https://github.com/dosu-ai/byoc),
at `deploy/k8s/chart/dosu` under the release's tag (releases before the
rename to `dosu` have it at `deploy/k8s/chart/adx`, so keep `path` in step
with `targetRevision`). Commit the values to your
GitOps repository and point an Application at both:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: dosu
  namespace: argocd
spec:
  project: default
  destination:
    server: https://kubernetes.default.svc
    namespace: dosu            # dosu-k8s-bootstrap's; don't let Argo CD create it
  sources:
    - repoURL: https://github.com/dosu-ai/byoc
      targetRevision: vX.Y.Z    # a release with the chart (v0.24.0 or later), and its image.digest
      path: deploy/k8s/chart/dosu
      helm:
        releaseName: dosu
        valueFiles:
          - $values/dosu/chart-values.yaml  # the app stack's chart_values
          - $values/dosu/overrides.yaml     # yours: replicas, resources, nodeSelector
    - repoURL: https://github.com/you/your-gitops
      targetRevision: main
      ref: values
  syncPolicy:
    automated: { prune: true, selfHeal: true }
    # Self-heal doesn't run a failed sync of the same revision again; this does.
    retry: { limit: 5, backoff: { duration: 30s, factor: 2, maxDuration: 5m } }
    syncOptions:
      - CreateNamespace=false
      - ServerSideApply=true
```

What to know:

- Argo CD runs Helm's hooks as its own, hook weights becoming waves. In
  PreSync: `dosu-init` (-20) writes the generated secrets to the store,
  `ExternalSecret/dosu-secrets` (-10) copies them, and `dosu-migrate` (-5) reads
  `POSTGRES_PASSWORD`. Argo CD waits for each to be healthy, so the
  ExternalSecret's first sync finds every secret. The Sync phase has its own
  waves, from `argocd.argoproj.io/sync-wave` annotations Helm ignores:
  everything else, the session store included (0); the `dosu-seshi-tokens-*`
  job (1), which waits for the session store and makes the tokens;
  `ExternalSecret/dosu-seshi-tokens` (2), a Sync hook in Argo CD though a
  pre-install hook in Helm; then `dosu-api`, `dosu-worker`, the api's HPA and
  PDB, and the `dosu-data` claim (3). `dosu-first-admin-named` is PostSync. Argo
  CD runs every hook on every sync, self-heal included. None of them replaces
  what exists.
- With External Secrets, the store must hold what only you and Dosu can
  give before the first sync, or `ExternalSecret/dosu-secrets` fails and the
  sync with it: Dosu
  writes `ADX_LICENSE_KEY`; you add versions to `OPENAI_API_KEY`,
  `ANTHROPIC_API_KEY` and `GOOGLE_CLIENT_SECRET`, plus
  `OPENAI_EMBEDDING_API_KEY` with `separateEmbeddingKey` and
  `POSTGRES_PASSWORD` with `database.passwordMode: provided`. The
  bootstrap's outputs name each one in Secret Manager or Secrets Manager.
- No secret goes in Git. With `secrets.provider: kubernetes`, create
  `dosu-secrets` out of band, or with your own sealed-secrets or SOPS tooling.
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
  `dosu-k8s-bootstrap`'s admission policies hold it as they hold Helm. To
  hold it to `dosu-manager`'s Role as well, give the bootstrap
  `manager_user = "system:serviceaccount:argocd:argocd-application-controller"`
  and run that controller without cluster-wide rights.
- On GKE, Argo CD can run in your Dosu installation's cluster while the
  project has no Binary Authorization policy of the bootstrap's
  (`binauthz_policy = false`, as the GKE guides set it). With the policy on,
  only images Dosu signed run anywhere in the cluster, Argo CD's included.

On EKS:

- Nothing of the installation's holds images cluster-wide, so Argo CD can run
  in its cluster: `dosu-k8s-bootstrap`'s admission policies bind to its
  namespace alone, and EKS has no Binary Authorization. A policy engine of
  your own (Kyverno, Gatekeeper, a Sigstore policy controller) must admit Argo
  CD's images and Dosu's `image.repository`.
- The identities need nothing from Argo CD. `dosu-aws-bootstrap` makes the
  Pod Identity associations for `dosu-seshi`, `dosu-seshi-worker` and
  `dosu-migrate`, and `dosu-k8s-bootstrap` makes those ServiceAccounts and
  `dosu-secrets` (annotated for IRSA): the chart makes no ServiceAccount, so
  Argo CD never prunes or changes one. The External Secrets Operator reads
  Secrets Manager as `dosu-secrets`, so pull mode with External Secrets needs
  the bootstrap's `eks.oidc_provider_arn` (or
  `external_secrets_controller_role_arn`) as push mode does.
- Images come from a private ECR repository by the nodes' role, with no
  pull secret: Dosu's (its account grants yours pull access) or your own
  copy (`oras copy --recursive` each release, then set `app.image_registry` and
  `app.image_name` before you take `chart_values`). Either way the node role
  needs `AmazonEC2ContainerRegistryPullOnly` (or `ReadOnly`), private nodes
  need a NAT or the `ecr.api`, `ecr.dkr` and `s3` VPC endpoints, and
  `dosu-k8s-bootstrap`'s `image_repository` must be the same repository. Argo
  CD reads the chart from the public mirror and needs no credentials.
- The app stack points the domain at the load balancer and adds its alarms
  only once the AWS Load Balancer Controller has made it from the chart's
  Ingress, so after Argo CD's first sync: apply the app stack again then (a
  later upgrade's apply does it too). Until then `kubectl -n dosu get ingress
  dosu` shows the load balancer's name.

`deploy/k8s/tests/chart-argocd/chart_argocd.sh` installs the chart this way
on kind.

### Moving a push-mode install to pull mode

Hand the release to Argo CD before taking Dosu's access away, or the app
stack uninstalls it:

1. Remove the release from the app stack's state, so the next apply doesn't
   destroy it: `tofu state list | grep helm_release`, then `tofu state rm`
   that address. On EKS the app stack's DNS record and alarms go with the
   release in pull mode (the stack makes nothing for the cluster): remove
   them from its state too and keep them yourself, or make your own.
2. Point the Application at the same release and values. On GKE those are
   the app stack's `chart_values`; on EKS start from
   `examples/values-eks.yaml`. Argo CD takes over the resources Helm made,
   labelled for the release `dosu` as they are.
3. Delete Helm's record of the release, so nobody uninstalls it by mistake:
   `kubectl -n dosu delete configmap -l owner=helm,name=dosu`.
4. Apply the bootstrap with `pull_mode` (`gke.pull_mode` on GKE) to revoke
   `dosu-manager`'s access to the cluster.

## Secrets that change

Pods read their Secrets as environment variables when they start, so a
changed value reaches a pod only when it restarts. The ExternalSecrets copy
the store every `secrets.externalSecrets.refreshInterval` (an hour by
default), and again at once when one is made, which Helm and Argo CD do on
each upgrade or sync.

- A new database password (`database.passwordMode: managed`): add the
  version in the store, then sync or upgrade. `dosu-init` sets the database
  to it, and pods still running with the old one can't open new connections
  until they restart:
  `kubectl -n dosu rollout restart deployment`, then the same for
  `statefulset`.
- A key you provide, or a session store token you replaced (the `seshi-tokens`
  job makes only the ones that are missing): wait until the ExternalSecret
  shows a sync after the change (`kubectl -n dosu get externalsecret`), then
  restart what reads it, `dosu-api` and `dosu-worker` for the session store's
  tokens.

## Removing it

`helm uninstall` leaves hooks, and the chart's ExternalSecrets are hooks
that Helm keeps besides (`helm.sh/resource-policy: keep`). Their Secrets
outlive them (`deletionPolicy: Retain`). After uninstalling, or before
switching `secrets.provider`, delete them yourself:

```sh
kubectl -n dosu delete externalsecret dosu-secrets dosu-seshi-tokens --ignore-not-found
kubectl -n dosu delete secret dosu-secrets dosu-seshi-tokens --ignore-not-found
```

## Testing

`deploy/k8s/tests/chart-kind/chart_kind.sh` installs the chart on kind as
`dosu-manager`, behind the bootstrap in `deny` mode, with Postgres and RustFS,
and checks that the jobs make the Secrets, every workload gets ready, and the
gateway routes and refuses as it should. CI (`deploy-k8s.yml`) runs it on
each supported minor.
