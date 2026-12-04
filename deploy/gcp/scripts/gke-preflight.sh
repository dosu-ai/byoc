#!/usr/bin/env bash
# Checks a GKE cluster for ADX, and writes the customer's handoffs to Dosu.
#
#   gke-preflight.sh before --project P --cluster NAME --location L --domain ADX_DOMAIN [options]
#     Before the bootstrap: checks the cluster, its project and its way out,
#     and prints H2, the environment report, ready to send. With
#     --sign-in-host HOST, the way out is checked to the identity provider
#     people sign in through when it isn't Google, in place of Google's
#     sign-in: the Okta domain, login.microsoftonline.com for Microsoft
#     Entra, or the host of another provider's issuer.
#   gke-preflight.sh after --project P --cluster NAME --location L --bootstrap-dir DIR
#     After adx-gke-customer: checks the SecretStore is Valid and the
#     ServiceAccounts are annotated, writes adx-bootstrap.json, and prints H5.
#   gke-preflight.sh secrets --project P --cluster NAME --location L
#     After H3, once you've filled your secrets: checks that they and the
#     license key Dosu wrote have a value (never reading one), and prints
#     the reply to H3.
#
# Run it as the project's owner, with cluster-admin in the current kubectl
# context. It changes nothing but a throwaway pod in --check-namespace, which
# it deletes. Checks go to stderr; the handoff message to stdout:
#
#   ./gke-preflight.sh before --project acme-adx --cluster prod --location us-central1 \
#     --domain adx.example.com > h2.txt
#
# ADX_MODEL_KEYS lists the model API keys the installation reads (its llm
# api_keys), default "OPENAI_API_KEY ANTHROPIC_API_KEY"; on Bedrock or Vertex
# AI set it empty, and the others' empty secrets are not failures.
# Needs bash, gcloud and jq, kubectl but for "secrets", and tofu or terraform
# for "after".
# Exits 1 if a required check fails.
set -euo pipefail

# Whether $1 is a model API key the installation doesn't read (ADX_MODEL_KEYS).
unused_model_key() {
  case $1 in OPENAI_API_KEY | ANTHROPIC_API_KEY | OPENROUTER_API_KEY | AZURE_AI_FOUNDRY_API_KEY) ;; *) return 1 ;; esac
  [[ " ${ADX_MODEL_KEYS-OPENAI_API_KEY ANTHROPIC_API_KEY} " != *" $1 "* ]]
}

# The variable a secret ID holds: adx-openai-api-key is OPENAI_API_KEY.
secret_env() { local e=${1#adx-}; e=${e//-/_}; printf '%s' "$e" | tr '[:lower:]' '[:upper:]'; }

usage() { sed -n '2,31p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

mode=${1:-}
[[ $mode == before || $mode == after || $mode == secrets ]] || usage 1
shift

project="" cluster="" location="" domain="" dns="delegate" alerts="" workspace=""
image="ghcr.io" dosu_cidrs="" bootstrap_dir="" check_ns="default" first_admin="" sign_in_host=""
while (($#)); do
  [[ $1 == -h || $1 == --help ]] && usage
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

tools=(gcloud jq)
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
provided=(adx-openai-api-key adx-anthropic-api-key adx-google-client-secret)
embedding=adx-openai-embedding-api-key
clients=" adx-google-client-secret adx-oidc-client-secret "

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

secrets() {
  echo "Checking ADX's secrets in $project" >&2
  local s when set_list="" labelled client=""
  labelled=$(g secrets list --filter 'labels.adx-secret-source=provided' --format 'value(name.basename())' 2> /dev/null || true)
  if [[ -n $labelled ]]; then
    provided=()
    while read -r s; do provided+=("$s"); done <<< "$labelled" # bash 3.2 has no mapfile
  fi
  for s in "${provided[@]}" adx-license-key; do
    if unused_model_key "$(secret_env "$s")"; then ok "$s not read (ADX_MODEL_KEYS)"; continue; fi
    if [[ $s == "$embedding" ]]; then
      if has_version "$s"; then ok "$s set"; set_list+="$s; "; else warn "$s has no value: fill it only with separate_embedding_key"; fi
    elif ! g secrets describe "$s" --format 'value(name)' > /dev/null 2>&1; then
      fail "$s doesn't exist yet: Dosu's platform stack makes it (H3 says when)"
    elif has_version "$s"; then
      when=$(g secrets versions list "$s" --filter 'state=ENABLED' --limit 1 --sort-by '~createTime' --format 'value(createTime)')
      ok "$s set $when"; set_list+="$s $when; "
      [[ $clients != *" $s "* ]] || client=$s
    elif [[ $s == adx-license-key ]]; then
      fail "$s has no value: Dosu writes it (H3); ask Dosu"
    elif [[ $clients != *" $s "* ]]; then
      fail "$s has no value"
    fi
  done
  [[ -n $client ]] || fail "adx-google-client-secret and adx-oidc-client-secret have no value: fill the one for your identity provider"
  ((failed == 0)) || { echo "Fix the failures above, then run this again." >&2; exit 1; }
  cat << MSG
H3 done: our secrets are set

Set (when): ${set_list%; }
MSG
}

after() {
  [[ -n $bootstrap_dir ]] || { echo "--bootstrap-dir is required" >&2; exit 1; }
  echo "Checking the bootstrap of $cluster" >&2

  local out tf
  tf=$(command -v tofu || command -v terraform) || { echo "tofu or terraform is required" >&2; exit 1; }
  out=$("$tf" -chdir="$bootstrap_dir" output -json bootstrap) || { echo "no bootstrap output in $bootstrap_dir" >&2; exit 1; }
  printf '%s\n' "$out" > adx-bootstrap.json
  ok "wrote adx-bootstrap.json (emails and names only)"

  local ns status sa annotated
  ns=$(jq -r '.gke.namespace' <<< "$out")
  status=$(kubectl get secretstore -n "$ns" adx -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2> /dev/null || true)
  # IAM can take a minute after the apply: InvalidProviderConfig, then Valid.
  if [[ $status == True ]]; then ok "SecretStore adx is Valid"; else fail "SecretStore adx isn't Valid (give IAM a minute after the apply, then run this again): kubectl describe secretstore -n $ns adx"; fi
  for sa in seshi seshi-worker migrate secrets; do
    annotated=$(kubectl get serviceaccount -n "$ns" "adx-$sa" -o jsonpath='{.metadata.annotations.iam\.gke\.io/gcp-service-account}' 2> /dev/null || true)
    if [[ -n $annotated ]]; then ok "adx-$sa acts as $annotated"; else fail "ServiceAccount adx-$sa has no Workload Identity annotation"; fi
  done
  local mode
  mode=$({ kubectl get validatingadmissionpolicybinding -o json 2> /dev/null || echo '{"items":[]}'; } | jq -r '[.items[] | select(.metadata.name | startswith("adx")) | .spec.validationActions[]] | unique | join(",")')

  ((failed == 0)) || { echo "Fix the failures above, then run this again." >&2; exit 1; }
  cat << MSG
H5: bootstrap done

Attached: adx-bootstrap.json
manager_service_account: $(jq -r .manager_service_account <<< "$out")
state_bucket: $(jq -r .state_bucket <<< "$out")
project_number: $(jq -r .project_number <<< "$out")
binauthz_service_agent: $(jq -r .binauthz_service_agent <<< "$out")
Binary Authorization policy set by the bootstrap: $(jq -r 'if .binauthz_policy then "yes" else "no (ours kept)" end' <<< "$out")
SecretStore adx: Valid
Admission policies: ${mode:-?}
MSG
}

case $mode in
  after) after; exit 0 ;;
  secrets) secrets; exit 0 ;;
esac

[[ -n $domain ]] || { echo "--domain is required" >&2; exit 1; }
echo "Checking $cluster in $project/$location for ADX" >&2

region=$location
[[ $location =~ -[a-z]$ ]] && region=${location%-*}

version=$(c .currentMasterVersion)
if [[ $(printf '%s\n1.35\n' "${version%%-*}" | sort -V | head -1) == 1.35 ]]; then ok "Kubernetes $version"; else fail "Kubernetes $version: ADX needs 1.35 or later"; fi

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
ok "the nodes run as $node_sas (they need to pull ADX's image: the bootstrap's node_service_account)"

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
  warn "other clusters in $project ($others) share its Workload Identity pool: none may make a namespace named adx"
fi

binauthz_mode=$(c '.binaryAuthorization.evaluationMode // "DISABLED"')
policy=$(g container binauthz policy export 2> /dev/null || true)
if [[ -z $policy ]]; then
  project_policy="none (API off)"
elif grep -qE 'clusterAdmissionRules|kubernetesNamespaceAdmissionRules|kubernetesServiceAccountAdmissionRules|istioServiceIdentityAdmissionRules' <<< "$policy" \
  || ! grep -q 'evaluationMode: ALWAYS_ALLOW' <<< "$policy"; then
  project_policy="custom"
  warn "$project has a Binary Authorization policy of its own: adx-gke-customer replaces it whole unless you set binauthz_policy = false"
else
  project_policy="default"
fi
ok "Binary Authorization on the cluster: $binauthz_mode; project policy: $project_policy"

drs=$(g resource-manager org-policies describe iam.allowedPolicyMemberDomains --effective --format json 2> /dev/null | jq -r '.listPolicy.allowedValues // [] | length' || echo 0)
((drs > 0)) && warn "domain restricted sharing is on: the binding for Dosu's account fails unless Dosu's Cloud Identity customer ID is allowed (ask Dosu for it)"

case $dns in
  zone:* | delegate) ;;
  dosu) ok "ADX's domain $domain is Dosu's: Dosu makes its zone here and delegates to it" ;;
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
egress=$(kubectl run "adx-preflight-$$" -n "$check_ns" --rm -i --quiet --restart=Never --image=curlimages/curl:8.11.1 \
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
H2: environment report for ADX on GKE

GCP project ID: $project
Project number: $number
Region: $region
GKE cluster name: $cluster
Cluster location: $location
Mode: $([[ $autopilot == true ]] && echo Autopilot || echo Standard)
Kubernetes version: $version
Node architectures: ${archs:-?}
Node service account(s): $node_sas
Gateway API: $channel
External Secrets Operator version: ${eso:-?}
Filestore CSI driver: $filestore
Control plane endpoint: $endpoint
Network: $network_id
Private services access: $psa
Binary Authorization: cluster $binauthz_mode, project policy $project_policy
ADX's domain: $domain
DNS plan: $dns
$([[ -n $sign_in_host ]] && echo "Sign-in host: $sign_in_host" || echo "Google Workspace domain(s): ${workspace:-?}")
Alert emails: ${alerts:-?}
First admin's email: ${first_admin:-none (the first-admin job on the day)}
Image source: $image
Egress check: $([[ -z $blocked ]] && echo pass || echo "blocked: $blocked")
Preflight: $([[ $failed == 0 ]] && echo "all required checks passed" || echo "FAILED, see above")
MSG
exit "$failed"
