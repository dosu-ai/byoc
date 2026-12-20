#!/usr/bin/env bash
# Checks a GKE cluster for a Dosu installation, and writes the customer's handoffs to Dosu.
#
#   gke-preflight.sh before --project P --cluster NAME --location L --domain ADX_DOMAIN [options]
#     Before the bootstrap: checks the cluster, its project and its way out,
#     and prints H2, the environment report, ready to send. With
#     --sign-in-host HOST, the way out is checked to the identity provider
#     people sign in through when it isn't Google, in place of Google's
#     sign-in: the Okta domain, login.microsoftonline.com for Microsoft
#     Entra, or the host of another provider's issuer.
#   gke-preflight.sh after --project P --cluster NAME --location L --bootstrap-dir DIR
#     After dosu-gke-customer: checks the SecretStore is Valid and the
#     ServiceAccounts are annotated, writes dosu-bootstrap.json, and prints H5.
#   gke-preflight.sh secrets --project P --cluster NAME --location L
#     After H3, once you've filled your secrets: checks that they and the
#     license key Dosu wrote have a value, that the models Dosu calls answer
#     (with the model API keys, or on Vertex AI), and prints the reply to H3.
#     A key goes from Secret Manager straight into curl's headers on stdin:
#     never into a variable, an argument, a file or the output. With
#     --skip-models, the models aren't tried and no key is read. --name NAME
#     if you set the bootstrap's name (default dosu): the secrets' names start
#     with it.
#
# Run it as the project's owner, with cluster-admin in the current kubectl
# context. It changes nothing but a throwaway pod in --check-namespace, which
# it deletes. Checks go to stderr; the handoff message to stdout:
#
#   ./gke-preflight.sh before --project acme-dosu --cluster prod --location us-central1 \
#     --domain dosu.example.com > h2.txt
#
# ADX_SIGN_IN=saml: people sign in through a SAML provider (oidc.provider
# "saml"), which has no client, so the Google and OpenID Connect clients'
# empty secrets are not failures.
# ADX_MODEL_KEYS lists the model API keys the installation reads (its llm
# api_keys), default "OPENAI_API_KEY ANTHROPIC_API_KEY"; on Bedrock or Vertex
# AI set it empty, and the others' empty secrets are not failures. With it
# empty and ADX_LLM_PROVIDER=vertex, "secrets" tries the models on Vertex AI
# in ADX_VERTEX_LOCATION (its GOOGLE_CLOUD_LOCATION, default global) with one
# tiny request each, as you: Dosu calls them as its own service account.
# Needs bash, gcloud, jq and curl, kubectl but for "secrets", and tofu or
# terraform for "after".
# Exits 1 if a required check fails.
set -euo pipefail

# Whether $1 is a model API key the installation doesn't read (ADX_MODEL_KEYS).
unused_model_key() {
  case $1 in OPENAI_API_KEY | ANTHROPIC_API_KEY | OPENROUTER_API_KEY | AZURE_AI_FOUNDRY_API_KEY) ;; *) return 1 ;; esac
  [[ " ${ADX_MODEL_KEYS-OPENAI_API_KEY ANTHROPIC_API_KEY} " != *" $1 "* ]]
}

# The variable a secret ID holds: dosu-openai-api-key is OPENAI_API_KEY.
secret_env() { local e=${1#"$install_name"-}; e=${e//-/_}; printf '%s' "$e" | tr '[:lower:]' '[:upper:]'; }

usage() { sed -n '2,39p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

mode=${1:-}
[[ $mode == before || $mode == after || $mode == secrets ]] || usage 1
shift

project="" cluster="" location="" domain="" dns="delegate" alerts="" workspace=""
image="ghcr.io" dosu_cidrs="" bootstrap_dir="" check_ns="default" first_admin="" sign_in_host="" skip_models=""
install_name="dosu"
while (($#)); do
  [[ $1 == -h || $1 == --help ]] && usage
  if [[ $1 == --skip-models ]]; then skip_models=1; shift; continue; fi
  (($# >= 2)) || { echo "$1 needs a value" >&2; usage 1; }
  case $1 in
    --project) project=$2 ;;
    --cluster) cluster=$2 ;;
    --location) location=$2 ;;
    --domain) domain=$2 ;;
    --dns) dns=$2 ;; # zone:MANAGED_ZONE | delegate | dosu
    --alert-emails) alerts=$2 ;;
    --workspace-domains) workspace=$2 ;;
    --first-admin-email) first_admin=$2 ;;
    --sign-in-host) sign_in_host=$2 ;;
    --image-source) image=$2 ;;
    --dosu-cidrs) dosu_cidrs=$2 ;;
    --bootstrap-dir) bootstrap_dir=$2 ;;
    --check-namespace) check_ns=$2 ;;
    --name) install_name=$2 ;;
    *) echo "unknown option: $1" >&2; usage 1 ;;
  esac
  shift 2
done
[[ -n $project ]] || project=$(gcloud config get-value project 2> /dev/null || true)
[[ -n $project && -n $cluster && -n $location ]] || { echo "--project, --cluster and --location are required" >&2; exit 1; }
[[ -z $sign_in_host || $sign_in_host =~ ^[A-Za-z0-9.-]+$ ]] || { echo "--sign-in-host must be a host name, such as acme.okta.com" >&2; exit 1; }

failed=0
ok() { printf '  ok    %s\n' "$*" >&2; }
warn() { printf '  warn  %s\n' "$*" >&2; }
fail() { printf '  FAIL  %s\n' "$*" >&2; failed=1; }

tools=(gcloud jq curl)
[[ $mode == secrets ]] || tools+=(kubectl)
for tool in "${tools[@]}"; do
  command -v "$tool" > /dev/null || { echo "$tool is required" >&2; exit 1; }
done

g() { gcloud --project "$project" --quiet "$@"; }
describe=$(g container clusters describe "$cluster" --location "$location" --format json) \
  || { echo "can't describe cluster $cluster in $project/$location (create it first: the bootstrap needs it)" >&2; exit 1; }
c() { jq -r "$1" <<< "$describe"; }
number=$(g projects describe "$project" --format 'value(projectNumber)' || true)
[[ -n $number ]] || { echo "can't read project $project's number" >&2; exit 1; }
# Every mode but secrets reads the cluster through kubectl's current context.
if [[ $mode != secrets ]] && ! kubectl version --request-timeout=10s > /dev/null 2>&1; then
  echo "kubectl can't reach a cluster: gcloud container clusters get-credentials $cluster --location $location --project $project --dns-endpoint" >&2
  exit 1
fi
# ...and that context must be this cluster, or the report mixes two.
if [[ $mode != secrets ]]; then
  server=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
  host=${server#https://}; host=${host%%/*}; host=${host%:*}
  endpoints=$(c '[.endpoint, .privateClusterConfig.privateEndpoint, .controlPlaneEndpointsConfig.dnsEndpointConfig.endpoint, .controlPlaneEndpointsConfig.ipEndpointsConfig.publicEndpoint, .controlPlaneEndpointsConfig.ipEndpointsConfig.privateEndpoint] | map(select(. != null and . != "")) | .[]')
  if grep -qxF "$host" <<< "$endpoints"; then
    :
  elif [[ $server == *connectgateway* && $server == *"/memberships/$cluster"* ]]; then
    : # Connect gateway, by membership name.
  else
    echo "kubectl's current context ($(kubectl config current-context), $server) isn't cluster $cluster: gcloud container clusters get-credentials $cluster --location $location --project $project --dns-endpoint" >&2
    exit 1
  fi
fi
pool="$project.svc.id.goog"

# The provided secrets, by Secret Manager ID: the base module labels them,
# extra_secrets included. Before it has run, the ones every installation has.
# The license key is Dosu's. The embedding key is needed only with
# separate_embedding_key, so an empty one is a warning. People sign in
# through one identity provider, so one of the two clients' secrets has a
# value and the other stays empty.
provided=("$install_name"-{openai-api-key,anthropic-api-key,google-client-secret})
embedding=$install_name-openai-embedding-api-key
clients=" $install_name-google-client-secret $install_name-oidc-client-secret "

# Whether the IPv4 CIDR $1 lies inside one of the comma-separated CIDRs $2.
covered() {
  local want=$1 net
  to_int() { local IFS=.; read -r a b c d <<< "$1"; echo $(((a << 24) + (b << 16) + (c << 8) + d)); }
  local w=${want%/*} wl=${want#*/}
  [[ $want == */* ]] || wl=32
  for net in ${2//,/ }; do
    local n=${net%/*} nl=${net#*/}
    [[ $net == */* ]] || nl=32
    ((nl <= wl)) || continue
    local mask=$(((0xffffffff << (32 - nl)) & 0xffffffff))
    if ((($(to_int "$w") & mask) == ($(to_int "$n") & mask))); then return 0; fi
  done
  return 1
}

has_version() {
  [[ -n $(g secrets versions list "$1" --filter 'state=ENABLED' --limit 1 --format 'value(name)' 2> /dev/null) ]]
}

# The models Dosu calls, as their own APIs name them (apps/backend: the
# agent's, memory's and the embeddings' defaults).
CLAUDE_MODELS="claude-sonnet-5-5 claude-opus-5-5 claude-haiku-5-5 claude-haiku-4-5 claude-opus-4-6"
GPT_MODELS="gpt-5.6-luna gpt-6.1-sol gpt-6.2-sol text-embedding-3-small"
# Vertex AI serves OpenAI's models from GPT-6 (registry.SUBSTITUTES).
VERTEX_GPT_MODELS="openai/gpt-6-luna openai/gpt-6.1-sol openai/gpt-6.2-sol"

# Prints "CODE MESSAGE" for one request whose credential header (first line
# of stdin) curl reads from stdin, so it never sits in a variable or argv.
# The body read back is the provider's error, never the credential.
ask() {
  local body code
  body=$(mktemp)
  code=$(curl -s -m 60 -o "$body" -w '%{http_code}' -H @- "$@" || true)
  printf '%s %s\n' "${code:-000}" "$(jq -r '(.error.message // .error // .message // "") | tostring' "$body" 2> /dev/null | head -c 160 | tr '\n' ' ' | sed 's/ *$//')"
  rm -f "$body"
}

# Reports one model's answer: $1 provider, $2 model, $3 "CODE MESSAGE", $4
# what it's served to. Returns 1 when the credential itself is refused, so
# the other models aren't tried with it.
judge() {
  local code=${3%% *} msg=${3#* }
  case $code in
    200) ok "$1 serves $2"; models_ok+="$2 " ;;
    401) fail "$1 refused the ${4:-key} (401): ${msg:-check it}"; return 1 ;;
    403) fail "$1 won't serve $2 to this ${4:-key} (403): ${msg:-check its access}" ;;
    404) fail "$1 doesn't serve $2 to this ${4:-key} (404): ${msg:-enable it, or ask Dosu}" ;;
    429) ok "$1 knows $2 but is rate limiting (429)"; models_ok+="$2 " ;;
    000) fail "can't reach $1 for $2"; return 1 ;;
    *) warn "$1 answered $code for $2: $msg" ;;
  esac
}

# The secret's value as a header line, piped from Secret Manager.
key_header() { printf '%s' "$1"; g secrets versions access latest --secret "$2" 2> /dev/null; printf '\n'; }

models() {
  local keys=" ${ADX_MODEL_KEYS-OPENAI_API_KEY ANTHROPIC_API_KEY} " m
  models_ok=""
  if [[ -z ${keys// /} && ${ADX_LLM_PROVIDER:-} != vertex ]]; then
    warn "no model API keys and ADX_LLM_PROVIDER isn't vertex: the models aren't tried here (the installation's Models page tries them after the install)"
    return
  fi
  if [[ -z ${keys// /} ]]; then
    gcloud auth print-access-token > /dev/null 2>&1 || { fail "gcloud has no access token to try Vertex AI with: gcloud auth login"; return; }
    local loc=${ADX_VERTEX_LOCATION:-global} host base
    host=aiplatform.googleapis.com
    [[ $loc == global ]] || host="$loc-$host"
    base="https://$host/v1/projects/$project/locations/$loc"
    echo "Trying the models on Vertex AI in $loc, as $(gcloud config get-value account 2> /dev/null)" >&2
    for m in $CLAUDE_MODELS; do
      judge "Vertex AI" "$m" "$({ printf 'Authorization: Bearer '; gcloud auth print-access-token; } | ask -X POST \
        -H 'Content-Type: application/json' "$base/publishers/anthropic/models/$m:rawPredict" \
        --data '{"anthropic_version":"vertex-2023-10-16","max_tokens":16,"messages":[{"role":"user","content":"Reply with the word OK."}]}')" project || break
    done
    for m in $VERTEX_GPT_MODELS; do
      judge "Vertex AI" "$m" "$({ printf 'Authorization: Bearer '; gcloud auth print-access-token; } | ask -X POST \
        -H 'Content-Type: application/json' "$base/endpoints/openapi/chat/completions" \
        --data "{\"model\":\"$m\",\"messages\":[{\"role\":\"user\",\"content\":\"Reply with the word OK.\"}]}")" project || break
    done
    return
  fi
  echo "Trying the models with the API keys (a lookup each, no tokens spent)" >&2
  if [[ $keys == *" ANTHROPIC_API_KEY "* ]] && has_version "$install_name-anthropic-api-key"; then
    for m in $CLAUDE_MODELS; do
      judge Anthropic "$m" "$(key_header 'x-api-key: ' "$install_name-anthropic-api-key" | ask -H 'anthropic-version: 2023-06-01' "https://api.anthropic.com/v1/models/$m")" || break
    done
  fi
  if [[ $keys == *" OPENAI_API_KEY "* ]] && has_version "$install_name-openai-api-key"; then
    for m in $GPT_MODELS; do
      judge OpenAI "$m" "$(key_header 'Authorization: Bearer ' "$install_name-openai-api-key" | ask "https://api.openai.com/v1/models/$m")" || break
    done
  fi
  for m in $keys; do
    [[ $m == OPENAI_API_KEY || $m == ANTHROPIC_API_KEY ]] || warn "$m's models aren't tried here"
  done
}

secrets() {
  echo "Checking the installation's secrets in $project" >&2
  local s when set_list="" labelled client=""
  labelled=$(g secrets list --filter 'labels.adx-secret-source=provided' --format 'value(name.basename())' 2> /dev/null || true)
  if [[ -n $labelled ]]; then
    provided=()
    while read -r s; do provided+=("$s"); done <<< "$labelled" # bash 3.2 has no mapfile
  fi
  for s in "${provided[@]}" "$install_name-license-key"; do
    if unused_model_key "$(secret_env "$s")"; then ok "$s not read (ADX_MODEL_KEYS)"; continue; fi
    if [[ $s == "$embedding" ]]; then
      if has_version "$s"; then ok "$s set"; set_list+="$s; "; else warn "$s has no value: fill it only with separate_embedding_key"; fi
    elif ! g secrets describe "$s" --format 'value(name)' > /dev/null 2>&1; then
      fail "$s doesn't exist yet: Dosu's platform stack makes it (H3 says when)"
    elif has_version "$s"; then
      when=$(g secrets versions list "$s" --filter 'state=ENABLED' --limit 1 --sort-by '~createTime' --format 'value(createTime)')
      ok "$s set $when"; set_list+="$s $when; "
      [[ $clients != *" $s "* ]] || client=$s
    elif [[ $s == "$install_name-license-key" ]]; then
      fail "$s has no value: Dosu writes it (H3); ask Dosu"
    elif [[ $clients != *" $s "* ]]; then
      fail "$s has no value"
    fi
  done
  [[ -n $client || ${ADX_SIGN_IN-} == saml ]] || fail "$install_name-google-client-secret and $install_name-oidc-client-secret have no value: fill the one for your identity provider, or with a SAML provider run this with ADX_SIGN_IN=saml"
  if [[ -n $skip_models ]]; then models_ok="not tried (--skip-models)"; else models; fi
  ((failed == 0)) || { echo "Fix the failures above, then run this again." >&2; exit 1; }
  cat << MSG
H3 done: our secrets are set

Set (when): ${set_list%; }
Models answering: ${models_ok:-none tried}
Model keys the installation reads (ADX_MODEL_KEYS): $(model_keys_report)
MSG
}

# The model keys the installation reads, for Dosu: it sets the app's
# llm.api_keys to match, since a workload that reads an empty secret doesn't
# start. Empty (models connected in the dashboard, or Bedrock/Vertex AI): [].
model_keys_report() {
  local keys
  keys=$(xargs <<< "${ADX_MODEL_KEYS-OPENAI_API_KEY ANTHROPIC_API_KEY}")
  if [[ -z $keys ]]; then echo 'none: app.llm.api_keys = []'; else echo "$keys"; fi
}

after() {
  [[ -n $bootstrap_dir ]] || { echo "--bootstrap-dir is required" >&2; exit 1; }
  echo "Checking the bootstrap of $cluster" >&2

  local out tf
  tf=$(command -v tofu || command -v terraform) || { echo "tofu or terraform is required" >&2; exit 1; }
  out=$("$tf" -chdir="$bootstrap_dir" output -json bootstrap) || { echo "no bootstrap output in $bootstrap_dir" >&2; exit 1; }
  printf '%s\n' "$out" > dosu-bootstrap.json
  ok "wrote dosu-bootstrap.json (emails and names only)"

  # The SecretStore and ServiceAccounts are named after the bootstrap: adx
  # for one from before the rename to Dosu, which outputs no name.
  local ns status sa annotated store
  ns=$(jq -r '.gke.namespace' <<< "$out")
  store=$(jq -r '.gke.name // .name // "adx"' <<< "$out")
  status=$(kubectl get secretstore -n "$ns" "$store" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2> /dev/null || true)
  # IAM can take a minute after the apply: InvalidProviderConfig, then Valid.
  if [[ $status == True ]]; then ok "SecretStore $store is Valid"; else fail "SecretStore $store isn't Valid (give IAM a minute after the apply, then run this again): kubectl describe secretstore -n $ns $store"; fi
  for sa in seshi seshi-worker migrate secrets; do
    annotated=$(kubectl get serviceaccount -n "$ns" "$store-$sa" -o jsonpath='{.metadata.annotations.iam\.gke\.io/gcp-service-account}' 2> /dev/null || true)
    if [[ -n $annotated ]]; then ok "$store-$sa acts as $annotated"; else fail "ServiceAccount $store-$sa has no Workload Identity annotation"; fi
  done
  local mode
  mode=$({ kubectl get validatingadmissionpolicybinding -o json 2> /dev/null || echo '{"items":[]}'; } | jq -r --arg store "$store" '[.items[] | select(.metadata.name | startswith($store)) | .spec.validationActions[]] | unique | join(",")')

  ((failed == 0)) || { echo "Fix the failures above, then run this again." >&2; exit 1; }
  cat << MSG
H5: bootstrap done

Attached: dosu-bootstrap.json
manager_service_account: $(jq -r .manager_service_account <<< "$out")
state_bucket: $(jq -r .state_bucket <<< "$out")
project_number: $(jq -r .project_number <<< "$out")
binauthz_service_agent: $(jq -r .binauthz_service_agent <<< "$out")
Binary Authorization policy set by the bootstrap: $(jq -r 'if .binauthz_policy then "yes" else "no (ours kept)" end' <<< "$out")
SecretStore $store: Valid
Admission policies: ${mode:-?}
MSG
}

case $mode in
  after) after; exit 0 ;;
  secrets) secrets; exit 0 ;;
esac

[[ -n $domain ]] || { echo "--domain is required" >&2; exit 1; }
echo "Checking $cluster in $project/$location for Dosu" >&2

region=$location
[[ $location =~ -[a-z]$ ]] && region=${location%-*}

version=$(c .currentMasterVersion)
if [[ $(printf '%s\n1.35\n' "${version%%-*}" | sort -V | head -1) == 1.35 ]]; then ok "Kubernetes $version"; else fail "Kubernetes $version: Dosu needs 1.35 or later"; fi

autopilot=$(c '.autopilot.enabled // false')
if [[ $autopilot == true ]]; then ok "Autopilot"; else ok "Standard"; fi

if [[ $(c '.workloadIdentityConfig.workloadPool // ""') == "$pool" ]]; then
  ok "Workload Identity, pool $pool"
else
  fail "Workload Identity is off: gcloud container clusters update $cluster --location $location --project $project --workload-pool $pool"
fi

channel=$(c '.networkConfig.gatewayApiConfig.channel // "CHANNEL_DISABLED"')
if [[ $channel != CHANNEL_DISABLED ]]; then ok "Gateway API ($channel)"; else fail "no Gateway API: gcloud container clusters update $cluster --location $location --project $project --gateway-api standard"; fi

node_sas="" archs="" big=0
if [[ $autopilot != true ]]; then
  pools=$(g container node-pools list --cluster "$cluster" --location "$location" --format json 2> /dev/null || echo '[]')
  bad=$(jq -r '[.[] | select(.config.workloadMetadataConfig.mode != "GKE_METADATA") | .name] | join(", ")' <<< "$pools")
  if [[ -z $bad ]]; then ok "every node pool uses GKE's metadata server"; else fail "node pool(s) $bad don't use GKE's metadata server: gcloud container node-pools update POOL --cluster $cluster --location $location --workload-metadata GKE_METADATA"; fi
  node_sas=$(jq -r --arg d "$number-compute@developer.gserviceaccount.com" '[.[] | .config.serviceAccount | if . == "default" or . == null then $d else . end] | unique | join(", ")' <<< "$pools")
  autoscaled=$(jq '[.[] | select(.autoscaling.enabled == true)] | length' <<< "$pools")
else
  node_sas=$(c '.autoscaling.autoprovisioningNodePoolDefaults.serviceAccount // "default"')
  [[ $node_sas == default ]] && node_sas="$number-compute@developer.gserviceaccount.com"
  autoscaled=1
fi
ok "the nodes run as $node_sas (they need to pull the installation's image: the bootstrap's node_service_account)"

nodes=$(kubectl get nodes -o json 2> /dev/null || echo '{"items":[]}')
archs=$(jq -r '[.items[].metadata.labels["kubernetes.io/arch"]] | unique | join(", ")' <<< "$nodes")
big=$(jq '[.items[] | select((.status.allocatable.cpu | if endswith("m") then (rtrimstr("m") | tonumber) else (tonumber * 1000) end) >= 3500)] | length' <<< "$nodes")
ok "nodes: ${archs:-none yet}"
if ((big > 0)); then
  ok "a node with 4 vCPU or more (seshi-worker requests 3, and GKE's DaemonSets take about 0.5)"
elif ((autoscaled > 0)); then
  warn "no 4-vCPU node yet: make sure the autoscaler can add one (seshi-worker requests 3 vCPU and 8 GiB)"
else
  warn "no node with 4 vCPU or more: seshi-worker (3 vCPU, 8 GiB) will stay Pending. On GKE an e2-standard-4 or t2a-standard-4 may not fit it (DaemonSets take about 0.5 vCPU): use 8 vCPU"
fi

# Room for Dosu: what its pods request at their minimum replicas (the chart's
# defaults: gateway 2 x 0.1, api 1, worker 2, dashboard 0.5, auth 0.25,
# seshi-api 2 and seshi-worker 3 vCPU), and a job's 0.5, against what the
# Ready, schedulable nodes have left after the pods already on them.
need_cpu=9450 need_mem=21248 # millicores, MiB
pods=$(kubectl get pods -A --field-selector=status.phase!=Succeeded,status.phase!=Failed -o json 2> /dev/null) || {
  warn "can't list the pods: the free capacity below counts none already running"
  pods='{"items":[]}'
}
read -r free_cpu free_mem free_nodes tainted < <(jq -rs --arg ns "$install_name" '
  def cpu: if . == null then 0 elif endswith("m") then rtrimstr("m") | tonumber else tonumber * 1000 end;
  def mem: if . == null then 0 else capture("^(?<n>[0-9.e+]+)(?<u>[A-Za-z]*)$") as $q
    | ($q.n | tonumber) * ({"": 1, Ki: 1024, Mi: 1048576, Gi: 1073741824, Ti: 1099511627776, k: 1e3, M: 1e6, G: 1e9, T: 1e12}[$q.u] // 1) / 1048576 end;
  (.[0].items | map(select(.spec.unschedulable != true
      and any(.status.conditions[]?; .type == "Ready" and .status == "True")
      and all(.spec.taints[]?; .effect != "NoSchedule" and .effect != "NoExecute")))) as $nodes
  | ($nodes | map(.metadata.name)) as $names
  | (.[1].items | map(select(.metadata.namespace != $ns and (.spec.nodeName as $n | $names | index($n))))
      | map(.spec.containers[].resources.requests // {})) as $used
  | [(($nodes | map(.status.allocatable.cpu | cpu) | add // 0) - ($used | map(.cpu | cpu) | add // 0) | floor),
     (($nodes | map(.status.allocatable.memory | mem) | add // 0) - ($used | map(.memory | mem) | add // 0) | floor),
     ($nodes | length),
     (.[0].items | map(select(any(.spec.taints[]?; .effect == "NoSchedule" or .effect == "NoExecute"))) | length)] | @tsv' <(printf '%s' "$nodes") <(printf '%s' "$pods")) || true
free_cpu=${free_cpu:-0} free_mem=${free_mem:-0} free_nodes=${free_nodes:-0} tainted=${tainted:-0}
free="$(awk -v c="$free_cpu" -v m="$free_mem" 'BEGIN { printf "%.1f vCPU and %.1f GiB", c / 1000, m / 1024 }') free on $free_nodes node(s)"
if ((free_cpu >= need_cpu && free_mem >= need_mem)); then
  ok "room for Dosu: $free (it requests about 9.5 vCPU and 21 GiB)"
elif [[ $autopilot == true ]]; then
  ok "$free: Autopilot adds nodes as the installation's pods ask (about 9.5 vCPU and 21 GiB)"
elif ((autoscaled > 0)); then
  warn "$free, and Dosu requests about 9.5 vCPU and 21 GiB: the first install waits on the autoscaler, and Argo CD shows it Progressing or Degraded meanwhile. To skip the wait, raise the pool's minimum: gcloud container clusters update $cluster --location $location --node-pool POOL --enable-autoscaling --min-nodes N"
elif ((tainted > 0)); then
  warn "$free, not counting $tainted tainted node(s) (GKE taints Arm nodes kubernetes.io/arch): Dosu requests about 9.5 vCPU and 21 GiB, so give its pods tolerations (the chart's tolerations) for those nodes, or add untainted ones"
else
  fail "$free, and Dosu requests about 9.5 vCPU and 21 GiB: its pods would stay Pending. Add nodes, or turn on the pool's autoscaler"
fi

if kubectl get crd secretstores.external-secrets.io > /dev/null 2>&1; then
  eso=$(kubectl get deployment -A -l app.kubernetes.io/name=external-secrets -o jsonpath='{.items[0].metadata.labels.app\.kubernetes\.io/version}' 2> /dev/null || true)
  ok "External Secrets Operator ${eso:-(version unknown)}"
else
  fail "no External Secrets Operator: helm install external-secrets --repo https://charts.external-secrets.io --version 2.15.0 -n external-secrets --create-namespace --wait"
fi

if [[ $(c '.addonsConfig.gcpFilestoreCsiDriverConfig.enabled // false') == true ]]; then
  filestore=yes; ok "Filestore CSI driver (a shared /data on standard-rwx)"
else
  filestore=no; warn "no Filestore CSI driver: each pod gets its own /data. For a shared one: gcloud container clusters update $cluster --location $location --update-addons GcpFilestoreCsiDriver=ENABLED"
fi

# How Dosu reaches the control plane: the DNS endpoint, which IAM gates, or
# the IP endpoint, which authorized networks gate.
dns_ep=$(c '.controlPlaneEndpointsConfig.dnsEndpointConfig.allowExternalTraffic // false')
if [[ $dns_ep == true ]]; then
  ok "DNS endpoint open to outside traffic (IAM decides: Dosu needs no authorized network)"
  endpoint="DNS endpoint"
else
  public=$(c '.controlPlaneEndpointsConfig.ipEndpointsConfig.enablePublicEndpoint // false')
  an=$(c '.controlPlaneEndpointsConfig.ipEndpointsConfig.authorizedNetworksConfig // {} | if .enabled then ([.cidrBlocks[]?.cidrBlock] | join(",")) else "any" end')
  if [[ $public != true ]]; then
    fail "the control plane has no outside endpoint Dosu can reach: gcloud container clusters update $cluster --location $location --enable-dns-access"
    endpoint="private"
  elif [[ $an == any ]]; then
    warn "the public IP endpoint admits any address: the DNS endpoint is safer (gcloud container clusters update $cluster --location $location --enable-dns-access)"
    endpoint="IP endpoint, open to all"
  else
    missing=""
    for d in ${dosu_cidrs//,/ }; do covered "$d" "$an" || missing+="$d,"; done
    if [[ -z $dosu_cidrs ]]; then
      fail "the IP endpoint admits only ${an:-nothing}: turn on the DNS endpoint (gcloud container clusters update $cluster --location $location --enable-dns-access), or pass --dosu-cidrs to check"
    elif [[ -n $missing ]]; then
      fail "the IP endpoint doesn't admit Dosu's ${missing%,}: turn on the DNS endpoint (gcloud container clusters update $cluster --location $location --enable-dns-access), or add them to its authorized networks"
    else
      ok "IP endpoint admits Dosu's CIDRs"
    fi
    endpoint="IP endpoint, $an"
  fi
fi

network=$(c .network)
network_id="projects/$project/global/networks/$network"
host=$(c '.networkConfig.network // ""' | sed -n 's|^projects/\([^/]*\)/.*|\1|p')
[[ -n $host && $host != "$project" ]] && network_id="projects/$host/global/networks/$network"
if [[ -n $(g services vpc-peerings list --network "$network" --format 'value(peering)' 2> /dev/null | grep servicenetworking || true) ]]; then
  psa=yes; ok "private services access on $network (Cloud SQL's private IP joins it)"
else
  psa=no; ok "no private services access on $network yet: Dosu makes it (create_private_service_access)"
fi
[[ -n $host && $host != "$project" ]] && warn "the cluster's VPC is in host project $host: pass its subnets as shared_vpc_subnets, and its owners set up private services access"

others=$(g container clusters list --format 'value(name)' | grep -vx "$cluster" | paste -sd, - || true)
if [[ -z $others ]]; then
  ok "the only cluster in $project"
else
  warn "other clusters in $project ($others) share its Workload Identity pool: none may make a namespace named $install_name"
fi

binauthz_mode=$(c '.binaryAuthorization.evaluationMode // "DISABLED"')
policy=$(g container binauthz policy export 2> /dev/null || true)
if [[ -z $policy ]]; then
  project_policy="none (API off)"
elif grep -qE 'clusterAdmissionRules|kubernetesNamespaceAdmissionRules|kubernetesServiceAccountAdmissionRules|istioServiceIdentityAdmissionRules' <<< "$policy" \
  || ! grep -q 'evaluationMode: ALWAYS_ALLOW' <<< "$policy"; then
  project_policy="custom"
  warn "$project has a Binary Authorization policy of its own: dosu-gke-customer replaces it whole unless you set binauthz_policy = false"
else
  project_policy="default"
fi
ok "Binary Authorization on the cluster: $binauthz_mode; project policy: $project_policy"

drs=$(g resource-manager org-policies describe iam.allowedPolicyMemberDomains --effective --format json 2> /dev/null | jq -r '.listPolicy.allowedValues // [] | length' || echo 0)
((drs > 0)) && warn "domain restricted sharing is on: the binding for Dosu's account fails unless Dosu's Cloud Identity customer ID is allowed (ask Dosu for it)"

case $dns in
  zone:* | delegate) ;;
  dosu) ok "The installation's domain $domain is Dosu's: Dosu makes its zone here and delegates to it" ;;
  *) fail "--dns must be zone:MANAGED_ZONE, delegate or dosu, not $dns" ;;
esac
if [[ $dns == zone:* ]]; then
  zone=${dns#zone:}
  zname=$(g dns managed-zones describe "$zone" --format 'value(dnsName)' 2> /dev/null || true)
  if [[ -n $zname && ("$domain." == "$zname" || "$domain." == *".$zname") ]]; then ok "zone $zone ($zname) holds $domain"; else fail "Cloud DNS zone $zone in $project doesn't hold $domain"; fi
fi

echo "Checking the way out, from a pod in $check_ns" >&2
# Google's sign-in, or the identity provider --sign-in-host names.
sign_in="https://accounts.google.com https://oauth2.googleapis.com"
[[ -z $sign_in_host ]] || sign_in="https://$sign_in_host"
# The pod's shell expands $u, not this one.
# shellcheck disable=SC2016
egress=$(kubectl run "dosu-preflight-$$" -n "$check_ns" --rm -i --quiet --restart=Never --image=curlimages/curl:8.11.1 \
  --overrides='{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":100,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"c","image":"curlimages/curl:8.11.1","securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}},"command":["sh","-c","for u in https://telemetry.dosu.dev/healthz https://api.openai.com https://api.anthropic.com '"$sign_in"' https://secretmanager.googleapis.com https://ghcr.io/v2/; do printf \"%s \" $u; curl -s -o /dev/null -m 10 -w \"%{http_code}\\n\" $u || true; done"]}]}}' 2> /dev/null || true)
blocked=""
while read -r url code; do
  [[ -z $url ]] && continue
  if [[ $code == 000 ]]; then blocked+="${url#https://} "; fail "can't reach $url"; else ok "reaches $url ($code)"; fi
done <<< "$egress"
[[ -n $egress ]] || { fail "the egress check pod didn't run (pass --check-namespace with a namespace that allows it)"; blocked="unknown"; }

if [[ -n $first_admin ]]; then
  first_admin=$(tr '[:upper:]' '[:lower:]' <<< "$first_admin")
  if [[ ! $first_admin =~ ^[^@[:space:]]+@[^@[:space:]]+$ ]]; then
    fail "--first-admin-email $first_admin isn't an email address"
  elif [[ -n $workspace && ",${workspace// /}," != *",${first_admin#*@},"* ]]; then
    warn "$first_admin isn't in the Workspace domain(s) $workspace, so Google won't let it sign in to an Internal client"
  else
    ok "the first admin will be $first_admin"
  fi
fi

((failed == 0)) || echo "Fix the failures above, then run this again." >&2

cat << MSG
H2: environment report for Dosu on GKE

GCP project ID: $project
Project number: $number
Region: $region
GKE cluster name: $cluster
Cluster location: $location
Mode: $([[ $autopilot == true ]] && echo Autopilot || echo Standard)
Kubernetes version: $version
Node architectures: ${archs:-?}
Free capacity now: $free (Dosu requests about 9.5 vCPU and 21 GiB)
Node service account(s): $node_sas
Gateway API: $channel
External Secrets Operator version: ${eso:-?}
Filestore CSI driver: $filestore
Control plane endpoint: $endpoint
Network: $network_id
Private services access: $psa
Binary Authorization: cluster $binauthz_mode, project policy $project_policy
Domain: $domain
DNS plan: $dns
$([[ -n $sign_in_host ]] && echo "Sign-in host: $sign_in_host" || echo "Google Workspace domain(s): ${workspace:-?}")
Alert emails: ${alerts:-?}
First admin's email: ${first_admin:-none (the first-admin job on the day)}
Image source: $image
Egress check: $([[ -z $blocked ]] && echo pass || echo "blocked: $blocked")
Preflight: $([[ $failed == 0 ]] && echo "all required checks passed" || echo "FAILED, see above")
MSG
exit "$failed"
