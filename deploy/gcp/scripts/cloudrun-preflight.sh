#!/usr/bin/env bash
# Checks a GCP project for Dosu on Cloud Run, and writes the customer's
# handoffs to Dosu.
#
#   cloudrun-preflight.sh before --project ID --region REGION --domain ADX_DOMAIN [options]
#     Before the bootstrap: checks the project, your access and the
#     organization's policies, and prints H2, the environment report.
#   cloudrun-preflight.sh after --project ID --bootstrap-dir DIR
#     After the bootstrap: checks what it made, writes dosu-bootstrap.json and
#     prints H5.
#   cloudrun-preflight.sh secrets --project ID
#     After Dosu's H3: checks the license key and the secrets you fill have a
#     value, without reading them, and prints your reply. --name NAME if you
#     set the bootstrap's name (default dosu): the secrets' names start with it.
#
# Run it as the project's Owner, with gcloud signed in (Cloud Shell is). It
# changes nothing. Checks go to stderr; the handoff message to stdout:
#
#   ./cloudrun-preflight.sh before --project acme-dosu --region us-central1 \
#     --domain dosu.example.com > h2.txt
#
# ADX_SIGN_IN=saml: people sign in through a SAML provider (oidc.provider
# "saml"), which has no client, so the Google and OpenID Connect clients'
# empty secrets are not failures.
# ADX_MODEL_KEYS lists the model API keys the installation reads (its llm
# api_keys), default "OPENAI_API_KEY ANTHROPIC_API_KEY"; on Bedrock or Vertex
# AI set it empty, and the others' empty secrets are not failures.
# Needs bash, gcloud, jq and curl (and tofu or terraform for "after"). Exits 1
# if a required check fails.
set -euo pipefail

# Whether $1 is a model API key the installation doesn't read (ADX_MODEL_KEYS).
unused_model_key() {
  case $1 in OPENAI_API_KEY | ANTHROPIC_API_KEY | OPENROUTER_API_KEY | AZURE_AI_FOUNDRY_API_KEY) ;; *) return 1 ;; esac
  [[ " ${ADX_MODEL_KEYS-OPENAI_API_KEY ANTHROPIC_API_KEY} " != *" $1 "* ]]
}

# The variable a secret ID holds: dosu-openai-api-key is OPENAI_API_KEY.
secret_env() { local e=${1#"$install_name"-}; e=${e//-/_}; printf '%s' "$e" | tr '[:lower:]' '[:upper:]'; }

usage() { sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

mode=${1:-}
[[ $mode == before || $mode == after || $mode == secrets ]] || usage 1
shift

project="" region="" domain="" dns="delegate" alerts="" workspace="" first_admin=""
image="dosu" shared_vpc="" kms="none" dosu_customer_id="" bootstrap_dir="" install_name="dosu"
while (($#)); do
  [[ $1 == -h || $1 == --help ]] || (($# >= 2)) || { echo "$1 needs a value" >&2; usage 1; }
  case $1 in
    --project) project=$2 ;;
    --region) region=$2 ;;
    --domain) domain=$2 ;;
    --dns) dns=$2 ;; # zone:ZONE_NAME | zone:PROJECT/ZONE_NAME | delegate | dosu
    --alert-emails) alerts=$2 ;;
    --workspace-domains) workspace=$2 ;;
    --first-admin-email) first_admin=$2 ;;
    --image-source) image=$2 ;;          # dosu | projects/P/locations/L/repositories/R, a mirror
    --shared-vpc-subnet) shared_vpc=$2 ;; # HOST_PROJECT/REGION/SUBNET
    --kms) kms=$2 ;;                      # none | create | projects/…/cryptoKeys/K
    --dosu-customer-id) dosu_customer_id=$2 ;;
    --bootstrap-dir) bootstrap_dir=$2 ;;
    --name) install_name=$2 ;;
    -h | --help) usage ;;
    *) echo "unknown option: $1" >&2; usage 1 ;;
  esac
  shift 2
done
[[ -n $project ]] || project=$(gcloud config get-value project 2> /dev/null || true)
[[ -n $project ]] || { echo "--project is required" >&2; exit 1; }

failed=0
ok() { printf '  ok    %s\n' "$*" >&2; }
warn() { printf '  warn  %s\n' "$*" >&2; }
fail() { printf '  FAIL  %s\n' "$*" >&2; failed=1; }

for tool in gcloud jq curl; do
  command -v "$tool" > /dev/null || { echo "$tool is required" >&2; exit 1; }
done

caller=$(gcloud config get-value account 2> /dev/null || true)
[[ -n $caller ]] || { echo "gcloud isn't signed in: gcloud auth login" >&2; exit 1; }
describe=$(gcloud projects describe "$project" --format=json 2> /dev/null) \
  || { echo "can't describe project $project as $caller" >&2; exit 1; }
number=$(jq -r .projectNumber <<< "$describe")
token=$(gcloud auth print-access-token)

# The permissions among $@ that the caller lacks on the project.
missing_permissions() {
  local body granted
  body=$(jq -nc '{permissions: $ARGS.positional}' --args "$@")
  granted=$(curl -sS -X POST "https://cloudresourcemanager.googleapis.com/v1/projects/$project:testIamPermissions" \
    -H "Authorization: Bearer $token" -H "Content-Type: application/json" -d "$body" | jq -r '.permissions // [] | .[]')
  local p
  for p in "$@"; do grep -qxF "$p" <<< "$granted" || echo "$p"; done
}

# A project's effective organization policy for a constraint, as JSON ({}
# when none applies or it can't be read).
effective() {
  gcloud resource-manager org-policies describe "$1" --project "$project" --effective --format=json 2> /dev/null || echo '{}'
}

secrets() {
  echo "Checking the secrets in $project" >&2
  local s versions set_list="" client="" n=$install_name
  for s in "$n"-{license-key,openai-api-key,anthropic-api-key,openrouter-api-key,azure-ai-foundry-api-key,google-client-secret,oidc-client-secret}; do
    case $s in
      "$n"-openrouter-api-key | "$n"-azure-ai-foundry-api-key) unused_model_key "$(secret_env "$s")" && continue ;;
      *-api-key) if unused_model_key "$(secret_env "$s")"; then ok "$s not read (ADX_MODEL_KEYS)"; continue; fi ;;
    esac
    if ! gcloud secrets describe "$s" --project "$project" > /dev/null 2>&1; then
      # A platform applied before Dosu knew other identity providers has none.
      [[ $s == "$n"-oidc-client-secret ]] && continue
      fail "$s doesn't exist yet: Dosu's platform stack makes it (H3)"
      continue
    fi
    versions=$(gcloud secrets versions list "$s" --project "$project" --filter=state=ENABLED --format='value(createTime)' --limit=1 --sort-by=~createTime 2> /dev/null || true)
    if [[ -z $versions ]]; then
      case $s in
        "$n"-license-key) fail "$s has no value: Dosu writes it (H3)" ;;
        # People sign in through one identity provider: the other client's
        # secret stays empty.
        "$n"-google-client-secret | "$n"-oidc-client-secret) ;;
        *) fail "$s has no value: fill it (your guide's step 9)" ;;
      esac
    else
      ok "$s set $versions"; set_list+="$s $versions; "
      [[ $s != "$n"-google-client-secret && $s != "$n"-oidc-client-secret ]] || client=$s
    fi
  done
  [[ -n $client || ${ADX_SIGN_IN-} == saml ]] || fail "$n-google-client-secret and $n-oidc-client-secret have no value: fill the one for your identity provider (your guide's step 9), or with a SAML provider run this with ADX_SIGN_IN=saml"
  ((failed == 0)) || { echo "Fix the failures above, then run this again." >&2; exit 1; }
  cat << EOF
H3 done: the secrets have values

Project: $project
Secrets with a value: ${set_list%; }
Model keys the installation reads (ADX_MODEL_KEYS): $(model_keys_report)
EOF
}

# The model keys the installation reads, for H3 done: Dosu sets the app's
# llm.api_keys to match, since services that mount an empty secret don't start.
model_keys_report() {
  local keys
  keys=$(xargs <<< "${ADX_MODEL_KEYS-OPENAI_API_KEY ANTHROPIC_API_KEY}")
  if [[ -z $keys ]]; then
    echo 'none (models connected in the dashboard): app.llm = { api_keys = [] }'
  else
    echo "$keys"
  fi
}

after() {
  [[ -n $bootstrap_dir ]] || { echo "--bootstrap-dir is required" >&2; exit 1; }
  echo "Checking the bootstrap in $project" >&2

  local tf out
  tf=$(command -v tofu || command -v terraform) || { echo "tofu or terraform is required" >&2; exit 1; }
  out=$("$tf" -chdir="$bootstrap_dir" output -json bootstrap) || { echo "no bootstrap output in $bootstrap_dir" >&2; exit 1; }
  printf '%s\n' "$out" > dosu-bootstrap.json
  ok "wrote dosu-bootstrap.json (names and emails only)"

  local manager state invoker disabled holders
  manager=$(jq -r .manager_service_account <<< "$out")
  state=$(jq -r .state_bucket <<< "$out")
  invoker=$(jq -r .invoker_access <<< "$out")
  [[ $(jq -r .runtime <<< "$out") == cloudrun ]] || fail "the bootstrap's runtime isn't cloudrun"

  disabled=$(gcloud iam service-accounts describe "$manager" --project "$project" --format='value(disabled)' 2> /dev/null || echo missing)
  case $disabled in
    missing) fail "$manager doesn't exist" ;;
    True) fail "$manager is disabled: gcloud iam service-accounts enable $manager" ;;
    *) ok "$manager exists" ;;
  esac
  holders=$(gcloud iam service-accounts get-iam-policy "$manager" --project "$project" --format=json 2> /dev/null \
    | jq -r '[.bindings[]? | select(.role == "roles/iam.serviceAccountTokenCreator") | .members[]] | join(", ")' || true)
  if [[ -n $holders ]]; then ok "Dosu may act as ${manager%%@*}: $holders"; else fail "nobody may act as ${manager%%@*}: is dosu_access false?"; fi

  if gcloud storage buckets describe "gs://$state" > /dev/null 2>&1; then ok "state bucket $state"; else fail "no state bucket $state"; fi

  local attestors policy mode
  # The REST API, for JSON: gcloud's policy export prints YAML.
  policy=$(curl -sS "https://binaryauthorization.googleapis.com/v1/projects/$project/policy" \
    -H "Authorization: Bearer $token" 2> /dev/null || true)
  attestors=$(jq -r '.defaultAdmissionRule.requireAttestationsBy // [] | join(", ")' <<< "$policy" 2> /dev/null || true)
  mode=$(jq -r '.defaultAdmissionRule.enforcementMode // ""' <<< "$policy" 2> /dev/null || true)
  if [[ -n $attestors ]]; then ok "Binary Authorization: $mode, by $attestors"; else fail "the Binary Authorization policy names no attestor"; fi

  local run_binauthz
  run_binauthz=$(effective constraints/run.allowedBinaryAuthorizationPolicies | jq -r '.listPolicy.allowedValues // [] | join(",")' || true)
  if [[ ",$run_binauthz," == *",default,"* ]]; then ok "Cloud Run must check Binary Authorization"; else warn "no run.allowedBinaryAuthorizationPolicies policy applies: Cloud Run checks images only where Dosu asks it to"; fi

  ((failed == 0)) || { echo "Fix the failures above, then run this again." >&2; exit 1; }
  cat << EOF
H5: bootstrap done

Attached: dosu-bootstrap.json
Project: $project ($number)
manager_service_account: $manager
state_bucket: $state
binauthz_service_agent: $(jq -r .binauthz_service_agent <<< "$out")
kms_key_id: $(jq -r '.kms_key_id // "none"' <<< "$out")
invoker_access: $invoker
Binary Authorization: $mode, attestors $attestors
EOF
}

case $mode in
  secrets) secrets; exit 0 ;;
  after) after; exit 0 ;;
esac

[[ -n $region ]] || { echo "--region is required" >&2; exit 1; }
[[ -n $domain ]] || { echo "--domain is required" >&2; exit 1; }
echo "Checking $project ($number) in $region for Dosu on Cloud Run, as $caller" >&2

parent=$(jq -r '.parent // {} | "\(.type // "none")/\(.id // "")"' <<< "$describe")
if [[ $parent == organization/* ]]; then ok "in $parent"; else warn "parent $parent: org policies below are read from the project"; fi

billing=$(gcloud billing projects describe "$project" --format='value(billingEnabled)' 2> /dev/null || true)
case $billing in
  True) ok "billing enabled" ;;
  False) fail "billing is off: link a billing account (gcloud billing projects link $project --billing-account=…)" ;;
  *) warn "couldn't read billing (needs billing.resourceAssociations.list): check it's enabled" ;;
esac

# What applying dosu-gcp-bootstrap takes beyond Owner's usual permissions.
need=(resourcemanager.projects.setIamPolicy iam.roles.create iam.serviceAccounts.create
  serviceusage.services.enable storage.buckets.create binaryauthorization.policy.update
  orgpolicy.policies.create)
lacking=$(missing_permissions "${need[@]}")
orgpolicy_admin=yes
if grep -qx orgpolicy.policies.create <<< "$lacking"; then
  orgpolicy_admin=no
  lacking=$(grep -vx orgpolicy.policies.create <<< "$lacking" || true)
fi
if [[ -z $lacking ]]; then
  ok "$caller can apply the bootstrap"
else
  fail "$caller lacks $(paste -sd, <<< "$lacking") on $project: apply as the project's Owner"
fi

# Organization policies that decide the bootstrap's settings.
drs=$(effective constraints/iam.allowedPolicyMemberDomains)
drs_values=$(jq -r '.listPolicy.allowedValues // [] | join(",")' <<< "$drs")
if [[ -z $drs_values ]]; then
  ok "no domain restricted sharing"
  drs_state="not enforced"
elif [[ -n $dosu_customer_id && ",$drs_values," == *",$dosu_customer_id,"* ]]; then
  ok "domain restricted sharing allows Dosu's customer ID $dosu_customer_id"
  drs_state="enforced, allows Dosu"
else
  fail "domain restricted sharing (iam.allowedPolicyMemberDomains) allows only $drs_values: allow Dosu's customer ID${dosu_customer_id:+ $dosu_customer_id} (H1) for $project, or the bootstrap can't let Dosu act as $install_name-manager"
  drs_state="enforced, Dosu not allowed"
fi

invoker_iam=$(gcloud org-policies describe run.managed.requireInvokerIam --project "$project" --effective --format=json 2> /dev/null \
  | jq -r 'if (.spec.rules // []) | any(.enforce == true) then "enforced" else "not enforced" end' || echo unknown)
[[ -n $invoker_iam ]] || invoker_iam=unknown
# check_off needs an exemption from requireInvokerIam when it's enforced
# (roles/orgpolicy.policyAdmin); all_users needs allUsers past domain
# restricted sharing.
if [[ $orgpolicy_admin == yes ]]; then
  invoker=check_off
  ok "invoker access check_off: the bootstrap exempts the project from requireInvokerIam ($invoker_iam)"
elif [[ $drs_values == "" ]]; then
  invoker=all_users
  warn "you can't set org policies (roles/orgpolicy.policyAdmin), so invoker_access = \"all_users\", which domain restricted sharing allows here. Also set require_binauthz_on_cloud_run = false only if a parent already enforces it"
else
  invoker=none
  fail "neither invoker access works: get roles/orgpolicy.policyAdmin on $project (for check_off), or allow allUsers past domain restricted sharing (for all_users)"
fi

run_binauthz=$(effective constraints/run.allowedBinaryAuthorizationPolicies | jq -r '.listPolicy.allowedValues // [] | join(",")')
if [[ -n $run_binauthz ]]; then
  ok "a parent already makes Cloud Run check Binary Authorization ($run_binauthz)"
elif [[ $orgpolicy_admin == yes ]]; then
  ok "the bootstrap will make Cloud Run check Binary Authorization"
else
  fail "the bootstrap can't make Cloud Run check Binary Authorization without roles/orgpolicy.policyAdmin, and no parent does"
fi

for constraint in sql.restrictPublicIp compute.vmExternalIpAccess; do
  policy=$(effective "constraints/$constraint")
  if [[ $(jq -r '.booleanPolicy.enforced // false' <<< "$policy") == true || $(jq -r '.listPolicy.allValues // ""' <<< "$policy") == DENY ]]; then
    ok "$constraint enforced"
  else
    warn "$constraint not enforced: keep it on so $install_name-manager can't give the database or a VM a public address"
  fi
done

locations=$(effective constraints/gcp.resourceLocations | jq -r '.listPolicy.allowedValues // [] | join(",")')
if [[ -z $locations ]]; then ok "no resource location policy"; else warn "resource locations limited to $locations: $region must be among them"; fi

# Anything else that runs here. The bootstrap replaces the project's Binary
# Authorization policy, and makes every Cloud Run workload check it.
enabled=$(gcloud services list --enabled --project "$project" --format='value(config.name)' 2> /dev/null || true)
others=""
if grep -qx run.googleapis.com <<< "$enabled"; then
  others=$( {
    gcloud run services list --project "$project" --format='value(metadata.name)' 2> /dev/null
    gcloud run jobs list --project "$project" --format='value(metadata.name)' 2> /dev/null
  } | grep -v "^$install_name-" | paste -sd, - || true)
fi
grep -qx container.googleapis.com <<< "$enabled" \
  && [[ -n $(gcloud container clusters list --project "$project" --format='value(name)' 2> /dev/null) ]] && others+="${others:+,}GKE clusters"
if [[ -z $others ]]; then
  ok "nothing else runs in $project"
else
  warn "$project also runs $others: the bootstrap's Binary Authorization policy would block their images. Use a project dedicated to Dosu"
fi

# The network the installation runs in: its own (Dosu's platform stack makes it, with
# Cloud NAT), or a Shared VPC subnet.
network="its own VPC, with Cloud NAT (Dosu makes it)"
if [[ -n $shared_vpc ]]; then
  IFS=/ read -r host sregion sname <<< "$shared_vpc"
  subnet=$(gcloud compute networks subnets describe "$sname" --region "$sregion" --project "$host" --format=json 2> /dev/null || true)
  if [[ -z $subnet ]]; then
    fail "can't read subnet $sname in $host/$sregion"
  else
    [[ $sregion == "$region" ]] || fail "the subnet is in $sregion, not $region"
    if [[ $(jq -r '.privateIpGoogleAccess // false' <<< "$subnet") == true ]]; then ok "subnet $sname has Private Google Access"; else fail "subnet $sname needs Private Google Access: gcloud compute networks subnets update $sname --region $sregion --project $host --enable-private-ip-google-access"; fi
    nats=$(gcloud compute routers list --project "$host" --regions "$sregion" --format=json 2> /dev/null | jq '[.[] | .nats // [] | .[]] | length' || echo 0)
    if ((${nats:-0} > 0)); then ok "Cloud NAT in $host/$sregion"; else warn "no Cloud NAT in $host/$sregion: Dosu needs outbound HTTPS (below)"; fi
  fi
  network="Shared VPC subnet projects/$host/regions/$sregion/subnetworks/$sname, cidr $(jq -r '.ipCidrRange // "?"' <<< "$subnet")"
fi

case $kms in
  none) ok "Google-managed encryption" ;;
  create) ok "the bootstrap makes a CMEK key (create_kms_key)" ;;
  projects/*)
    loc=$(cut -d/ -f4 <<< "$kms")
    if gcloud kms keys describe "$kms" > /dev/null 2>&1; then
      if [[ $loc == "$region" ]]; then ok "CMEK key $kms"; else fail "the key is in $loc, not $region"; fi
    else
      fail "can't read the key $kms"
    fi
    ;;
  *) fail "--kms must be none, create or projects/…/cryptoKeys/KEY" ;;
esac

# With image source dosu, Cloud Run pulls from Dosu's registry, in another
# organization: a VPC Service Controls perimeter around this project blocks
# that unless it has an ingress or egress rule for it.
check_vpc_sc() {
  local org policies policy
  org=$(gcloud projects get-ancestors "$project" --format=json 2> /dev/null \
    | jq -r '.[] | select(.type == "organization") | .id') || org=""
  if [[ -z $org ]]; then
    ok "no organization above $project, so no VPC Service Controls perimeter"
    return
  fi
  if ! policies=$(gcloud access-context-manager policies list --organization "$org" --format='value(name)' 2> /dev/null); then
    warn "can't read VPC Service Controls in organization $org: if a perimeter holds $project, Cloud Run can't pull from Dosu's registry; keep your own copy (--image-source)"
    return
  fi
  for policy in $policies; do
    if gcloud access-context-manager perimeters list --policy "$policy" --format=json 2> /dev/null \
      | jq -e --arg p "projects/$number" '[.[] | (.status.resources // []) + (.spec.resources // [])] | flatten | index($p) != null' > /dev/null; then
      warn "$project is in a VPC Service Controls perimeter (policy $policy): Cloud Run can't pull from Dosu's registry unless the perimeter lets it; otherwise keep your own copy (--image-source)"
      return
    fi
  done
  ok "$project is in no VPC Service Controls perimeter"
}

case $image in
  dosu)
    ok "images straight from Dosu's registry: Dosu grants service-$number@serverless-robot-prod.iam.gserviceaccount.com and $install_name-manager read access after the bootstrap"
    check_vpc_sc
    ;;
  projects/*/locations/*/repositories/*)
    if gcloud artifacts repositories describe "$(basename "$image")" --project "$(cut -d/ -f2 <<< "$image")" \
      --location "$(cut -d/ -f4 <<< "$image")" > /dev/null 2>&1; then
      ok "image mirror $image ($install_name-manager needs roles/artifactregistry.reader on it, if it's in another project)"
    else
      fail "can't read the repository $image"
    fi
    ;;
  *) fail "--image-source must be dosu or projects/P/locations/L/repositories/R" ;;
esac

case $dns in
  delegate) ;;
  dosu)
    if [[ $domain == *.cloud.dosu.dev ]]; then
      ok "The installation's domain $domain is Dosu's: Dosu makes its zone here and delegates to it"
    else
      fail "with --dns dosu, the installation's domain must be the one Dosu offered in H1, under cloud.dosu.dev, not $domain"
    fi
    ;;
  zone:*)
    zone=${dns#zone:} zproject=$project
    [[ $zone == */* ]] && { zproject=${zone%%/*}; zone=${zone#*/}; }
    zname=$(gcloud dns managed-zones describe "$zone" --project "$zproject" --format='value(dnsName)' 2> /dev/null || true)
    if [[ -n $zname && ( "$domain." == "$zname" || "$domain." == *".$zname" ) ]]; then
      ok "zone $zone ($zname) holds $domain"
      [[ $zproject == "$project" ]] || warn "the zone is in $zproject: grant $install_name-manager roles/dns.admin on it after the bootstrap"
    else
      fail "zone $zone in $zproject doesn't hold $domain"
    fi
    ;;
  *) fail "--dns must be zone:ZONE_NAME, zone:PROJECT/ZONE_NAME, delegate or dosu, not $dns" ;;
esac

if [[ -n $first_admin ]]; then
  first_admin=$(tr '[:upper:]' '[:lower:]' <<< "$first_admin")
  if [[ ! $first_admin =~ ^[^@[:space:]]+@[^@[:space:]]+$ ]]; then
    fail "--first-admin-email $first_admin isn't an email address"
  elif ws=$(tr '[:upper:]' '[:lower:]' <<< "${workspace// /}") && [[ -n $ws && ",$ws," != *",${first_admin#*@},"* ]]; then
    warn "$first_admin isn't in the Workspace domain(s) $workspace, so Google won't let it sign in to an Internal client"
  else
    ok "the first admin will be $first_admin"
  fi
fi

((failed == 0)) || echo "Fix the failures above, then run this again." >&2

cat << EOF
H2: environment report for Dosu on Cloud Run

GCP project ID: $project
Project number: $number
Parent: $parent
Region: $region
Applied by: $caller
Org policy admin: $orgpolicy_admin
Invoker access: $invoker
Domain restricted sharing: $drs_state
requireInvokerIam: $invoker_iam
Network: $network
CMEK: $kms
Other workloads in the project: ${others:-none}
Domain: $domain
DNS plan: $dns
Google Workspace domain(s): ${workspace:-?}
Alert emails: ${alerts:-?}
First admin's email: ${first_admin:-none (the first-admin job on the day)}
Image source: $image
Cloud Run service agent: service-$number@serverless-robot-prod.iam.gserviceaccount.com
Preflight: $([[ $failed == 0 ]] && echo "all required checks passed" || echo "FAILED, see above")
EOF
exit "$failed"
