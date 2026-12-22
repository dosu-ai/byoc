{{/*
Every pod here is held to its row of dosu-k8s-bootstrap's components by
admission policies: its app.kubernetes.io/component label, its own
ServiceAccount, one container running /opt/adx/image/run/<component> with no
arguments, the image by digest, only the Secret keys its row allows, and no
ServiceAccount token except for the init and seshi-tokens jobs.
*/}}

{{/* What the installation's objects are named after (its name value): root
or a dict with ctx. Installations made before the rename keep "adx". */}}
{{- define "adx.name" -}}
{{- if hasKey . "ctx" }}{{ .ctx.Values.name }}{{ else }}{{ .Values.name }}{{ end -}}
{{- end }}

{{- define "adx.labels" -}}
app.kubernetes.io/name: {{ .Values.name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/part-of: adx
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/version: {{ .Values.version | default .Chart.AppVersion | replace "+" "_" | quote }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | quote }}
{{- end }}

{{/* (dict "ctx" $ "component" "api") */}}
{{- define "adx.componentLabels" -}}
{{ include "adx.labels" .ctx }}
app.kubernetes.io/component: {{ .component }}
{{- end }}

{{- define "adx.selectorLabels" -}}
app.kubernetes.io/name: {{ .ctx.Values.name }}
app.kubernetes.io/instance: {{ .ctx.Release.Name }}
app.kubernetes.io/component: {{ .component }}
{{- end }}

{{- define "adx.url" -}}
{{- $url := required "url is required: the address people open ADX at, with https://" .Values.url -}}
{{- if not (hasPrefix "https://" $url) -}}
{{- fail "url must start with https://" -}}
{{- end -}}
{{- trimSuffix "/" $url -}}
{{- end }}

{{- define "adx.host" -}}
{{- include "adx.url" . | trimPrefix "https://" | splitList "/" | first -}}
{{- end }}

{{- define "adx.image" -}}
{{- $digest := required "image.digest is required: the release's image digest (sha256:...)" .Values.image.digest -}}
{{- if not (regexMatch "^sha256:[0-9a-f]{64}$" $digest) -}}
{{- fail "image.digest must be sha256: and 64 hex digits" -}}
{{- end -}}
{{- printf "%s@%s" .Values.image.repository $digest -}}
{{- end }}

{{/* The two Secrets the chart reads. The jobs (or the External Secrets Operator) write them. */}}
{{- define "adx.secret" -}}{{ include "adx.name" . }}-secrets{{- end }}
{{- define "adx.seshiTokenSecret" -}}{{ include "adx.name" . }}-seshi-tokens{{- end }}

{{/* Argo CD's sync waves for the Sync phase (Helm ignores them). Everything
else is in wave 0, seshi included. The seshi-tokens job runs once seshi is
ready, the ExternalSecret that copies its tokens comes next, when every token
exists (so its first sync succeeds), and the api and worker, which can't get
ready without the tokens, come last, with the claim they mount. */}}
{{- define "adx.syncWave" -}}
{{- get (dict "seshi-tokens" "1" "seshi-tokens-secret" "2" "backend" "3") . -}}
{{- end }}

{{- define "adx.seshiTokenKeys" -}}
{{- list "ADX_SESHI_ADMIN_TOKEN" "ADX_SESHI_SERVICE_TOKEN" "ADX_SESHI_SQL_TOKEN" | toJson -}}
{{- end }}

{{/* The secrets the init job makes when they are missing. The auth service's SAML key with a SAML
provider only: an external store set up before it existed has no such secret. */}}
{{- define "adx.generatedSecrets" -}}
{{- $all := list "POSTGRES_PASSWORD" "JWT_SECRET" "GOTRUE_JWT_KEYS" "SUPABASE_API_KEY" "SUPABASE_PUBLISHABLE_KEY" "LOCAL_TOKEN_ENCRYPTION_KEY" "SUPABASE_AUTH_ADMIN_PASSWORD" "ADX_SESHI_ADMIN_TOKEN" "ADX_SESHI_SERVICE_TOKEN" "ADX_SESHI_SQL_TOKEN" "ADX_INSTALLATION_ID" "ADX_SEALING_KEY" -}}
{{- if eq (include "adx.oidcProvider" .) "saml" }}{{ $all = append $all "GOTRUE_SAML_PRIVATE_KEY" }}{{ end -}}
{{- $all | toJson -}}
{{- end }}

{{- define "adx.allSecrets" -}}
{{- $all := concat (include "adx.generatedSecrets" . | fromJsonArray) (include "adx.llmSecrets" . | fromJsonArray) (list "ADX_LICENSE_KEY" "OPENAI_EMBEDDING_API_KEY" "GOOGLE_CLIENT_SECRET" "OIDC_CLIENT_SECRET") -}}
{{- $all | toJson -}}
{{- end }}

{{/* The model providers' keys; the api and worker read those in llm.apiKeys. */}}
{{- define "adx.llmSecrets" -}}
{{- list "OPENAI_API_KEY" "ANTHROPIC_API_KEY" "OPENROUTER_API_KEY" "AZURE_AI_FOUNDRY_API_KEY" | toJson -}}
{{- end }}

{{/* The identity provider people sign in through when it isn't Google: okta, entra, oidc or saml. Empty for Google.
People sign in through one: googleClientId or oidc, not both, not neither. */}}
{{- define "adx.oidcProvider" -}}
{{- with .Values.oidc.provider -}}
{{- if $.Values.googleClientId }}{{ fail "googleClientId and oidc.provider are both set: people sign in through one identity provider" }}{{ end -}}
{{- $_ := required "oidc.issuer is required: the Okta domain, the Microsoft Entra tenant ID, the provider's issuer, or the SAML metadata URL" $.Values.oidc.issuer -}}
{{- if eq . "saml" -}}
{{- if $.Values.oidc.clientId }}{{ fail "oidc.clientId is not used with provider saml, which has no client" }}{{ end -}}
{{- if not (hasPrefix "https://" $.Values.oidc.issuer) }}{{ fail "oidc.issuer is the https address of the identity provider's SAML metadata with provider saml" }}{{ end -}}
{{- else -}}
{{- $_ := required "oidc.clientId is required: the OAuth client's ID" $.Values.oidc.clientId -}}
{{- end -}}
{{- if has . (list "oidc" "saml") }}{{ $_ := required (printf "oidc.name is required with provider %s: the name on the sign-in button" .) $.Values.oidc.name }}{{ end -}}
{{- . -}}
{{- else -}}
{{- $_ := required "googleClientId or oidc.provider is required: the identity provider people sign in through" .Values.googleClientId -}}
{{- end -}}
{{- end }}

{{/* The provided secrets this installation has no use for: they may be missing, and nothing reads them.
The other identity provider's secret, the model keys not in llm.apiKeys, and the embedding key without
separateEmbeddingKey. */}}
{{- define "adx.unusedSecrets" -}}
{{- $provider := include "adx.oidcProvider" . -}}
{{- $unused := list -}}
{{- if $provider }}{{ $unused = append $unused "GOOGLE_CLIENT_SECRET" }}{{ end -}}
{{- if has $provider (list "" "saml") }}{{ $unused = append $unused "OIDC_CLIENT_SECRET" }}{{ end -}}
{{- range (include "adx.llmSecrets" . | fromJsonArray) -}}
{{- if not (has . $.Values.llm.apiKeys) }}{{ $unused = append $unused . }}{{ end -}}
{{- end -}}
{{- if not .Values.separateEmbeddingKey }}{{ $unused = append $unused "OPENAI_EMBEDDING_API_KEY" }}{{ end -}}
{{- $unused | toJson -}}
{{- end }}

{{/* ADX_SECRETS for the jobs: {VARIABLE: NAME} in the store they write. */}}
{{- define "adx.secretNames" -}}
{{- if eq .Values.secrets.provider "kubernetes" -}}
{{- $tokens := include "adx.seshiTokenKeys" . | fromJsonArray -}}
{{- $names := dict -}}
{{- range (include "adx.allSecrets" . | fromJsonArray) -}}
{{- $_ := set $names . (printf "%s/%s" (ternary (include "adx.seshiTokenSecret" $) (include "adx.secret" $) (has . $tokens)) .) -}}
{{- end -}}
{{- $names | toJson -}}
{{- else -}}
{{- $names := .Values.secrets.externalSecrets.names -}}
{{- $unused := include "adx.unusedSecrets" . | fromJsonArray -}}
{{- range (include "adx.allSecrets" . | fromJsonArray) -}}
{{- if and (not (hasKey $names .)) (not (has . $unused)) -}}
{{- fail (printf "secrets.externalSecrets.names lacks %s: the cloud bootstrap's outputs list every secret's name" .) -}}
{{- end -}}
{{- end -}}
{{- $names | toJson -}}
{{- end -}}
{{- end }}

{{/* ADX_CLOUD for the jobs: where the secrets live. */}}
{{- define "adx.cloud" -}}
{{- if eq .Values.secrets.provider "kubernetes" -}}kubernetes{{- else -}}{{ .Values.secrets.externalSecrets.cloud }}{{- end -}}
{{- end }}

{{/* ExternalSecrets that init and seshi-tokens ask to sync. */}}
{{- define "adx.externalSecretNames" -}}
{{- if eq .Values.secrets.provider "external-secrets" -}}
{{- list (include "adx.secret" .) (include "adx.seshiTokenSecret" .) | toJson -}}
{{- else -}}[]{{- end -}}
{{- end }}

{{/* One env var from a Secret key: (dict "name" "VAR" "key" "KEY" "secret" "dosu-secrets") */}}
{{- define "adx.secretEnv" -}}
- name: {{ .name }}
  valueFrom:
    secretKeyRef:
      name: {{ .secret }}
      key: {{ .key | default .name }}
{{- end }}

{{- define "adx.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: 10001
runAsGroup: 10001
fsGroup: 10001
fsGroupChangePolicy: OnRootMismatch
seccompProfile:
  type: RuntimeDefault
{{- end }}

{{- define "adx.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
runAsNonRoot: true
capabilities:
  drop: ["ALL"]
{{- end }}

{{/* What every pod shares: (dict "ctx" $ "component" "api" "sa" "dosu-api") */}}
{{- define "adx.podCommon" -}}
{{- $v := .ctx.Values -}}
serviceAccountName: {{ .sa }}
{{- if not .token }}
automountServiceAccountToken: false
{{- end }}
enableServiceLinks: false
securityContext:
  {{- include "adx.podSecurityContext" . | nindent 2 }}
{{- with $v.imagePullSecrets }}
imagePullSecrets:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with $v.nodeSelector }}
nodeSelector:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with $v.tolerations }}
tolerations:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with $v.affinity }}
affinity:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end }}

{{/* The container's first lines: (dict "ctx" $ "component" "api") */}}
{{- define "adx.containerHead" -}}
name: {{ .component }}
image: {{ include "adx.image" .ctx }}
imagePullPolicy: {{ .ctx.Values.image.pullPolicy }}
command: ["/opt/adx/image/run/{{ .component }}"]
securityContext:
  {{- include "adx.containerSecurityContext" . | nindent 2 }}
{{- end }}

{{- define "adx.podAnnotations" -}}
{{- with .Values.podAnnotations }}
{{ toYaml . }}
{{- end }}
{{- end }}

{{/* The database's address, for every workload that connects to it. */}}
{{- define "adx.databaseEnv" -}}
- name: DB_HOST
  value: {{ required "database.host is required" .Values.database.host | quote }}
- name: DB_PORT
  value: {{ .Values.database.port | quote }}
- name: ADX_DB_SSLMODE
  value: {{ .Values.database.sslmode | quote }}
{{- end }}

{{/* What the jobs that write secrets share. */}}
{{- define "adx.jobEnv" -}}
- name: ADX_CLOUD
  value: {{ include "adx.cloud" . | quote }}
- name: ADX_SECRETS
  value: {{ include "adx.secretNames" . | quote }}
- name: ADX_EXTERNAL_SECRETS
  value: {{ include "adx.externalSecretNames" . | quote }}
- name: ADX_EXTERNAL_SECRETS_API
  value: {{ .Values.secrets.externalSecrets.apiVersion | quote }}
{{- end }}

{{- define "adx.seshiInternalUrl" -}}
http://{{ .Values.name }}-seshi.{{ .Release.Namespace }}.svc:7200
{{- end }}

{{- define "adx.authInternalUrl" -}}
http://{{ .Values.name }}-auth.{{ .Release.Namespace }}.svc:9999
{{- end }}

{{/* seshi's files: its config (a ConfigMap) and sealing key (a key of dosu-secrets). */}}
{{- define "adx.seshiKeyFile" -}}/var/run/adx/seshi-key/sealing.key{{- end }}

{{- define "adx.seshiVolumeMounts" -}}
- name: tmp
  mountPath: /tmp
- name: seshi-config
  mountPath: /etc/adx/seshi
  readOnly: true
- name: seshi-key
  mountPath: /var/run/adx/seshi-key
  readOnly: true
{{- end }}

{{- define "adx.seshiVolumes" -}}
- name: tmp
  emptyDir:
    sizeLimit: 2Gi
- name: seshi-config
  configMap:
    name: {{ include "adx.name" . }}-seshi
- name: seshi-key
  secret:
    secretName: {{ include "adx.secret" . }}
    # Readable by the pod's group (fsGroup), never by others.
    defaultMode: 0440
    items:
      - key: ADX_SEALING_KEY
        path: sealing.key
{{- end }}

{{- define "adx.seshiEnv" -}}
- name: SESHI_CONFIG
  value: /etc/adx/seshi/seshi.toml
- name: ADX_SESHI_KEY_FILE
  value: {{ include "adx.seshiKeyFile" . }}
{{- with .Values.seshi.rebuilds }}
{{- /* capture.rebuilds as a variable, not TOML: a [capture] table here would
clash with one in seshi.extraToml. */}}
- name: SESHI_CAPTURE__REBUILDS
  value: {{ . | quote }}
{{- end }}
{{- if .Values.seshi.staticKeys.enabled }}
{{ include "adx.secretEnv" (dict "name" .Values.seshi.staticKeys.accessKeyIdKey "secret" (include "adx.secret" .)) }}
{{ include "adx.secretEnv" (dict "name" .Values.seshi.staticKeys.secretAccessKeyKey "secret" (include "adx.secret" .)) }}
{{- end }}
{{- end }}

{{/* A hash of what the seshi pods read, so they roll when it changes. */}}
{{- define "adx.seshiConfigHash" -}}
{{- include (print .Template.BasePath "/seshi-config.yaml") . | sha256sum | trunc 12 -}}
{{- end }}

{{/* image/static.env and image/with-env, for the API and the worker, as deploy/aws/modules/ecs's backend_env. */}}
{{- define "adx.backendEnv" -}}
{{- $url := include "adx.url" . -}}
{{- $secret := include "adx.secret" . -}}
{{- $tokens := include "adx.seshiTokenSecret" . -}}
{{- $env := dict
  "DEPLOY_ENV" "local"
  "SERVICE_NAME" "dosu-adx"
  "SENTRY_DSN" ""
  "CACHE_MODE" "memory"
  "DBOS_CONDUCTOR_KEY" ""
  "DBOS__APPVERSION" "adx"
  "RUN_SCHEDULES" "true"
  "DB_POOL_SIZE" "8"
  "DB_POOL_MAX_OVERFLOW" "8"
  "DBOS_CONNECTION_POOL_SIZE" "6"
  "DBOS_POOL_MAX_OVERFLOW" "4"
  "SUPABASE_URL" $url
  "DOSU_API_URL" $url
  "ADX_CHECKOUTS_DIR" "/data/checkouts"
  "PI_RUNNER_NODE" "node"
  "PI_RUNNER_ENTRYPOINT" "agent_runtime/pi_runner/dist/runner.js"
  "ADX_SESHI_CONFIG_DIR" "/data/seshi"
  "ADX_SESHI_RELEASES_DIR" "/opt/seshi/releases"
  "SITE_URL" $url
  "PUBLIC_API_HOST" $url
  "FRONTEND_APP_BASE_URL" $url
  "SUPABASE_PUBLIC_URL" $url
  "API_EXTERNAL_URL" $url
  "ADX_SESHI_URL" (printf "%s/seshi" $url)
  "ADX_SESHI_INTERNAL_URL" (include "adx.seshiInternalUrl" .)
-}}
{{- with .Values.openaiBaseUrl }}{{ $_ := set $env "OPENAI_BASE_URL" . }}{{ end -}}
{{- with .Values.anthropicBaseUrl }}{{ $_ := set $env "ANTHROPIC_BASE_URL" . }}{{ end -}}
{{- with .Values.telemetryUrl }}{{ $_ := set $env "ADX_TELEMETRY_URL" . }}{{ end -}}
{{- with .Values.cloudRegion }}{{ $_ := set $env "AWS_REGION" . }}{{ end -}}
{{- with .Values.llm.provider }}{{ $_ := set $env "ADX_LLM_PROVIDER" . }}{{ end -}}
{{- with .Values.llm.claudeProvider }}{{ $_ := set $env "ADX_CLAUDE_PROVIDER" . }}{{ end -}}
{{- with .Values.llm.gptProvider }}{{ $_ := set $env "ADX_GPT_PROVIDER" . }}{{ end -}}
{{- with .Values.llm.embeddingProvider }}{{ $_ := set $env "ADX_EMBEDDING_PROVIDER" . }}{{ end -}}
{{- with .Values.llm.embeddingModel }}{{ $_ := set $env "ADX_EMBEDDING_MODEL" . }}{{ end -}}
{{- range $k, $v := .Values.llm.env }}{{ if not (hasKey $env $k) }}{{ $_ := set $env $k (toString $v) }}{{ end }}{{ end -}}
{{- include "adx.databaseEnv" . }}
{{- range $k := keys $env | sortAlpha }}
- name: {{ $k }}
  value: {{ get $env $k | quote }}
{{- end }}
{{- $keys := list "POSTGRES_PASSWORD" "JWT_SECRET" "SUPABASE_API_KEY" "SUPABASE_PUBLISHABLE_KEY" "LOCAL_TOKEN_ENCRYPTION_KEY" -}}
{{- $keys = concat $keys .Values.llm.apiKeys (list "ADX_LICENSE_KEY" "ADX_INSTALLATION_ID") -}}
{{- if .Values.separateEmbeddingKey }}{{ $keys = append $keys "OPENAI_EMBEDDING_API_KEY" }}{{ end -}}
{{- range $keys }}
{{ include "adx.secretEnv" (dict "name" . "secret" $secret) }}
{{- end }}
{{- range (include "adx.seshiTokenKeys" . | fromJsonArray) }}
{{ include "adx.secretEnv" (dict "name" . "secret" $tokens) }}
{{- end }}
{{- end }}

{{/* /data for the API and the worker. */}}
{{- define "adx.dataVolume" -}}
- name: data
{{- if .Values.persistence.data.shared }}
  persistentVolumeClaim:
    claimName: {{ .Values.persistence.data.claimName | default (printf "%s-data" .Values.name) }}
{{- else }}
  emptyDir:
    sizeLimit: {{ .Values.persistence.emptyDirSizeLimit }}
{{- end }}
{{- end }}

{{/* The region the jobs call the cloud's APIs in (Secrets Manager, RDS). */}}
{{- define "adx.cloudRegionEnv" -}}
{{- with .Values.cloudRegion }}
- name: AWS_REGION
  value: {{ . | quote }}
{{- /* boto3 reads only AWS_DEFAULT_REGION; Rust's object_store reads AWS_REGION. ECS sets both, Pod Identity neither. */}}
- name: AWS_DEFAULT_REGION
  value: {{ . | quote }}
{{- end }}
{{- end }}

{{/* A NetworkPolicy peer: this release's pods of one component. */}}
{{- define "adx.peer" -}}
- podSelector:
    matchLabels:
      app.kubernetes.io/instance: {{ .ctx.Release.Name }}
      app.kubernetes.io/component: {{ .component }}
{{- end }}
