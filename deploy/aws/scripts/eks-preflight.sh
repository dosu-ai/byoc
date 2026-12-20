#!/usr/bin/env bash
# Checks an EKS cluster for a Dosu installation, and writes the customer's handoff to Dosu.
#
#   eks-preflight.sh before --cluster NAME --domain ADX_DOMAIN [options]
#     Before the bootstraps: checks the cluster and its way out, and prints
#     H2, the environment report, ready to send. --sign-in-host HOST when
#     people sign in through a provider other than Google (the Okta domain,
#     login.microsoftonline.com, or the host of the provider's issuer): the
#     way out is checked to HOST instead of Google's sign-in.
#   eks-preflight.sh after --cluster NAME --bootstrap-dir DIR
#     After both bootstraps: checks the secrets have values and the
#     SecretStore is Valid, writes dosu-bootstrap.json, and prints H5.
#     --bootstrap-stack STACK instead of --bootstrap-dir if you applied the
#     AWS half as the CloudFormation stack STACK.
#
# Run it as the account's admin, with cluster-admin in the current kubectl
# context. It changes nothing but a throwaway pod in --check-namespace, which
# it deletes. Checks go to stderr; the handoff message to stdout:
#
#   ./eks-preflight.sh before --cluster prod --domain dosu.example.com > h2.txt
#
# ADX_SIGN_IN=saml: people sign in through a SAML provider (oidc.provider
# "saml"), which has no client, so the Google and OpenID Connect clients'
# empty secrets are not failures.
# ADX_MODEL_KEYS lists the model API keys the installation reads (its llm
# api_keys), default "OPENAI_API_KEY ANTHROPIC_API_KEY"; on Bedrock or Vertex
# AI set it empty, and the others' empty secrets are not failures.
# Needs bash, the AWS CLI v2, kubectl and jq (and tofu or terraform for
# "after"). Exits 1 if a required check fails.
set -euo pipefail

# Whether $1 is a model API key the installation doesn't read (ADX_MODEL_KEYS).
unused_model_key() {
  case $1 in OPENAI_API_KEY | ANTHROPIC_API_KEY | OPENROUTER_API_KEY | AZURE_AI_FOUNDRY_API_KEY) ;; *) return 1 ;; esac
  [[ " ${ADX_MODEL_KEYS-OPENAI_API_KEY ANTHROPIC_API_KEY} " != *" $1 "* ]]
}

usage() { sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

mode=${1:-}
[[ $mode == before || $mode == after ]] || usage 1
shift

cluster="" domain="" dns="delegate" alerts="" workspace="" image="961884801455.dkr.ecr.us-west-2.amazonaws.com/dosu-adx"
default_image=$image
dosu_cidrs="" bootstrap_dir="" bootstrap_stack="" check_ns="default" first_admin="" sign_in_host=""
region=${AWS_REGION:-${AWS_DEFAULT_REGION:-}}
while (($#)); do
  case $1 in
    --cluster) cluster=$2 ;;
    --region) region=$2 ;;
    --domain) domain=$2 ;;
    --dns) dns=$2 ;; # zone:ZONE_ID | delegate | dosu
    --alert-emails) alerts=$2 ;;
    --workspace-domains) workspace=$2 ;;
    --first-admin-email) first_admin=$2 ;;
    --sign-in-host) sign_in_host=$2 ;;
    --image-source) image=$2 ;;
    --dosu-cidrs) dosu_cidrs=$2 ;;
    --bootstrap-dir) bootstrap_dir=$2 ;;
    --bootstrap-stack) bootstrap_stack=$2 ;;
    --check-namespace) check_ns=$2 ;;
    -h | --help) usage ;;
    *) echo "unknown option: $1" >&2; usage 1 ;;
  esac
  shift 2
done

# The registry the image comes from: Dosu's ECR (H1) or a mirror, as
# REGISTRY/REPOSITORY.
registry=${image%%/*}
[[ $image == */* && $registry =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+(:[0-9]+)?$ ]] || { echo "--image-source $image isn't REGISTRY/REPOSITORY, like $default_image" >&2; usage 1; }
[[ -z $sign_in_host || $sign_in_host =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || { echo "--sign-in-host $sign_in_host isn't a host name, like acme.okta.com" >&2; usage 1; }
[[ -n $cluster ]] || { echo "--cluster is required" >&2; exit 1; }
[[ -n $region ]] || region=$(aws configure get region || true)
[[ -n $region ]] || { echo "--region (or AWS_REGION) is required" >&2; exit 1; }
export AWS_REGION=$region AWS_PAGER=""

failed=0
ok() { printf '  ok    %s\n' "$*" >&2; }
warn() { printf '  warn  %s\n' "$*" >&2; }
fail() { printf '  FAIL  %s\n' "$*" >&2; failed=1; }

for tool in aws kubectl jq; do
  command -v "$tool" > /dev/null || { echo "$tool is required" >&2; exit 1; }
done

describe=$(aws eks describe-cluster --name "$cluster" --output json) || { echo "can't describe cluster $cluster in $region" >&2; exit 1; }
c() { jq -r "$1" <<< "$describe"; }
account=$(aws sts get-caller-identity --query Account --output text)
auto_mode=$(c '.cluster.computeConfig.enabled // false')

after() {
  [[ -n $bootstrap_dir || -n $bootstrap_stack ]] || { echo "--bootstrap-dir or --bootstrap-stack is required" >&2; exit 1; }
  echo "Checking the bootstraps of $cluster" >&2

  local out tf
  if [[ -n $bootstrap_stack ]]; then
    # One output per module output, named by its description, as JSON.
    out=$(aws cloudformation describe-stacks --stack-name "$bootstrap_stack" --query 'Stacks[0].Outputs' --output json \
      | jq 'map(select(.OutputKey | startswith("Bootstrap")) | {key: .Description, value: (.OutputValue | fromjson)}) | from_entries') \
      || { echo "can't read the outputs of stack $bootstrap_stack" >&2; exit 1; }
  else
    tf=$(command -v tofu || command -v terraform) || { echo "tofu or terraform is required" >&2; exit 1; }
    out=$("$tf" -chdir="$bootstrap_dir" output -json bootstrap) || { echo "no bootstrap output in $bootstrap_dir" >&2; exit 1; }
  fi
  printf '%s\n' "$out" > dosu-bootstrap.json
  ok "wrote dosu-bootstrap.json (ARNs and names only)"

  local name secret set_list="" sign_in=""
  for name in $(jq -r '.provided_secrets | keys[]' <<< "$out"); do
    secret=$(jq -r --arg n "$name" '.provided_secrets[$n]' <<< "$out")
    case $name in OPENAI_EMBEDDING_API_KEY) continue ;; esac
    if unused_model_key "$name"; then ok "$secret not read (ADX_MODEL_KEYS)"; continue; fi
    # A secret created without a value has no version yet; LastChangedDate
    # alone doesn't tell.
    local versions changed
    # shellcheck disable=SC2016 # backticks are JMESPath literals
    read -r versions changed < <(aws secretsmanager describe-secret --secret-id "$secret" \
      --query '[length(keys(VersionIdsToStages || `{}`)), LastChangedDate]' --output text)
    if [[ $versions == 0 ]]; then
      # The sign-in client's secret: Google's or another provider's, one of
      # the two (below).
      case $name in
        GOOGLE_CLIENT_SECRET | OIDC_CLIENT_SECRET) ;;
        *) fail "$secret has no value" ;;
      esac
    else
      ok "$secret set $changed"; set_list+="$secret $changed; "
      case $name in GOOGLE_CLIENT_SECRET | OIDC_CLIENT_SECRET) sign_in=$secret ;; esac
    fi
  done
  [[ -n $sign_in || ${ADX_SIGN_IN-} == saml ]] || fail "neither the Google nor the OpenID Connect client's secret has a value: fill the one for the identity provider people sign in through (with a SAML provider, run this with ADX_SIGN_IN=saml)"

  # The SecretStore is named after the bootstrap: adx for one from before
  # the rename to Dosu, which outputs no name.
  local ns status store
  ns=$(jq -r '.eks.namespace' <<< "$out")
  store=$(jq -r '.eks.name // .name // "adx"' <<< "$out")
  status=$(kubectl get secretstore -n "$ns" "$store" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2> /dev/null || true)
  if [[ $status == True ]]; then ok "SecretStore $store is Valid"; else fail "SecretStore $store isn't Valid: kubectl describe secretstore -n $ns $store"; fi
  if [[ $auto_mode == true ]]; then
    if kubectl get ingressclass alb > /dev/null 2>&1; then ok "IngressClass alb exists"; else fail "no IngressClass alb: set eks_auto_mode_ingress_class = true"; fi
  fi
  local mode
  mode=$(kubectl get validatingadmissionpolicybinding -o json 2> /dev/null | jq -r --arg store "$store" '[.items[] | select(.metadata.name | startswith($store)) | .spec.validationActions[]] | unique | join(",")')

  ((failed == 0)) || { echo "Fix the failures above, then run this again." >&2; exit 1; }
  cat << EOF
H5: bootstraps done

Attached: dosu-bootstrap.json
manager_role_arn: $(jq -r .manager_role_arn <<< "$out")
state_bucket: $(jq -r .state_bucket <<< "$out")
Provided secrets set: ${set_list%; }
Model keys the installation reads (ADX_MODEL_KEYS): $(model_keys_report)
SecretStore $store: Valid
Admission policies: ${mode:-?}
EOF
}

# The model keys the installation reads, for Dosu: it sets the app's
# llm.api_keys to match, since a workload that reads an empty secret doesn't
# start. Empty (models connected in the dashboard, or Bedrock/Vertex AI): [].
model_keys_report() {
  local keys
  keys=$(xargs <<< "${ADX_MODEL_KEYS-OPENAI_API_KEY ANTHROPIC_API_KEY}")
  if [[ -z $keys ]]; then echo 'none: app.llm.api_keys = []'; else echo "$keys"; fi
}

if [[ $mode == after ]]; then
  after
  exit 0
fi

[[ -n $domain ]] || { echo "--domain is required" >&2; exit 1; }
echo "Checking $cluster in $account/$region for Dosu" >&2

version=$(c .cluster.version)
if [[ $(printf '%s\n1.35\n' "$version" | sort -V | head -1) == 1.35 ]]; then ok "Kubernetes $version"; else fail "Kubernetes $version: Dosu needs 1.35 or later"; fi
# AWS's default policy keeps a cluster on its version past standard support,
# billed at the extended-support rate. Not the installation's to decide; worth knowing.
support=$(c '.cluster.upgradePolicy.supportType // "EXTENDED"')
if [[ $support == EXTENDED ]]; then warn "version policy EXTENDED: past standard support EKS bills extended support (aws eks update-cluster-config --name $cluster --upgrade-policy supportType=STANDARD opts out)"; else ok "version policy $support"; fi

auth=$(c .cluster.accessConfig.authenticationMode)
case $auth in
  API | API_AND_CONFIG_MAP) ok "authentication mode $auth" ;;
  *) fail "authentication mode $auth: aws eks update-cluster-config --name $cluster --access-config authenticationMode=API_AND_CONFIG_MAP" ;;
esac

if [[ $auto_mode == true ]]; then
  ok "Auto Mode (Pod Identity and the load balancer controller are built in)"
  lb=auto-mode
else
  if aws eks describe-addon --cluster-name "$cluster" --addon-name eks-pod-identity-agent > /dev/null 2>&1; then
    ok "EKS Pod Identity Agent add-on"
  else
    fail "no EKS Pod Identity Agent: aws eks create-addon --cluster-name $cluster --addon-name eks-pod-identity-agent"
  fi
  if kubectl get deployment -A -l app.kubernetes.io/name=aws-load-balancer-controller -o name 2> /dev/null | grep -q .; then
    ok "AWS Load Balancer Controller"
  else
    fail "no AWS Load Balancer Controller: install it (or use EKS Auto Mode)"
  fi
  lb=aws
fi

issuer=$(c '.cluster.identity.oidc.issuer // ""')
oidc_arn=""
if [[ -n $issuer ]]; then
  oidc_arn="arn:aws:iam::$account:oidc-provider/${issuer#https://}"
  if aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$oidc_arn" > /dev/null 2>&1; then
    ok "IAM OIDC provider $oidc_arn"
  else
    fail "no IAM OIDC provider for $issuer: eksctl utils associate-iam-oidc-provider --cluster $cluster --approve"
    oidc_arn=""
  fi
fi

if kubectl get crd secretstores.external-secrets.io > /dev/null 2>&1; then
  eso=$(kubectl get deployment -A -l app.kubernetes.io/name=external-secrets -o jsonpath='{.items[0].metadata.labels.app\.kubernetes\.io/version}' 2> /dev/null || true)
  ok "External Secrets Operator ${eso:-(version unknown)}"
else
  fail "no External Secrets Operator: helm install external-secrets --repo https://charts.external-secrets.io --version 2.15.0 -n external-secrets --create-namespace --wait"
fi

nodes=$(kubectl get nodes -o json)
archs=$(jq -r '[.items[].metadata.labels["kubernetes.io/arch"]] | unique | join(", ")' <<< "$nodes")
fargate=$(jq '[.items[] | select(.metadata.labels["eks.amazonaws.com/compute-type"] == "fargate")] | length' <<< "$nodes")
total=$(jq '.items | length' <<< "$nodes")
big=$(jq '[.items[] | select((.status.allocatable.cpu | if endswith("m") then (rtrimstr("m") | tonumber) else (tonumber * 1000) end) >= 3500)] | length' <<< "$nodes")
if ((total > 0 && fargate == total)); then fail "only Fargate nodes: Pod Identity needs EC2 nodes"; else ok "nodes: $archs"; fi
if ((big > 0)); then
  ok "a node with 4 vCPU or more (seshi-worker requests 3)"
elif [[ $auto_mode == true ]]; then
  ok "no 4-vCPU node yet: Auto Mode adds one when seshi-worker needs it"
else
  warn "no node with 4 vCPU or more: seshi-worker (3 vCPU, 8 GiB) will stay Pending until one joins"
fi

public=$(c .cluster.resourcesVpcConfig.endpointPublicAccess)
cidrs=$(c '.cluster.resourcesVpcConfig.publicAccessCidrs | join(",")')
if [[ $public != true ]]; then
  fail "the API endpoint is private: Dosu can't reach it (pull mode; talk to Dosu)"
  endpoint="private"
elif [[ $cidrs == 0.0.0.0/0 ]]; then
  ok "API endpoint public to all"
  endpoint="public, open to all"
else
  missing=""
  for d in ${dosu_cidrs//,/ }; do [[ ",$cidrs," == *",$d,"* ]] || missing+="$d,"; done
  if [[ -n $missing ]]; then
    fail "the API endpoint doesn't admit Dosu's ${missing%,}: aws eks update-cluster-config --name $cluster --resources-vpc-config publicAccessCidrs=$cidrs,${missing%,}"
  elif [[ -z $dosu_cidrs ]]; then
    warn "the API endpoint admits only $cidrs: pass --dosu-cidrs (from Dosu's kickoff) to check"
  else
    ok "API endpoint admits Dosu's CIDRs"
  fi
  endpoint="public, $cidrs"
fi

if [[ $(c '[.cluster.logging.clusterLogging[] | select(.enabled) | .types[]] | index("audit")') != null ]]; then
  ok "audit logging on"
else
  warn "audit logging off: it records Dosu's every request. aws eks update-cluster-config --name $cluster --logging '{\"clusterLogging\":[{\"types\":[\"audit\"],\"enabled\":true}]}'"
fi

vpc=$(c .cluster.resourcesVpcConfig.vpcId)
sg=$(c .cluster.resourcesVpcConfig.clusterSecurityGroupId)
vpc_cidr=$(aws ec2 describe-vpcs --vpc-ids "$vpc" --query 'Vpcs[0].CidrBlock' --output text)
subnets=$(aws ec2 describe-subnets --filters "Name=vpc-id,Values=$vpc" "Name=tag:kubernetes.io/role/internal-elb,Values=1" \
  --query 'Subnets[].[AvailabilityZone,SubnetId]' --output text | sort -u -k1,1 | head -2 | awk '{print $2}' | paste -sd, -)
if [[ $(tr ',' '\n' <<< "$subnets" | grep -c .) -ge 2 ]]; then
  ok "private subnets $subnets"
else
  fail "couldn't find two private subnets in different AZs (tagged kubernetes.io/role/internal-elb=1): fill them in by hand"
fi

case $dns in
  zone:* | delegate) ;;
  dosu)
    if [[ $domain =~ ^[a-z0-9-]+\.cloud\.dosu\.dev$ ]]; then
      ok "The installation's domain $domain is Dosu's: Dosu makes its zone here and delegates to it"
    else
      fail "with --dns dosu, --domain is the hostname H1 offered, under cloud.dosu.dev, not $domain"
    fi
    ;;
  *) fail "--dns must be zone:ZONE_ID, delegate or dosu, not $dns" ;;
esac
if [[ $dns == zone:* ]]; then
  zone=${dns#zone:}
  zname=$(aws route53 get-hosted-zone --id "$zone" --query HostedZone.Name --output text 2> /dev/null || true)
  if [[ -n $zname && ( "$domain." == "$zname" || "$domain." == *".$zname" ) ]]; then ok "zone $zone ($zname) holds $domain"; else fail "zone $zone doesn't hold $domain"; fi
fi

echo "Checking the way out, from a pod in $check_ns" >&2
# The identity provider people sign in through: Google's sign-in, or the
# host --sign-in-host names.
sign_in_urls="https://accounts.google.com https://oauth2.googleapis.com"
[[ -z $sign_in_host ]] || sign_in_urls="https://$sign_in_host"
# The pod's shell expands $u, not this one.
# shellcheck disable=SC2016
egress=$(kubectl run "dosu-preflight-$$" -n "$check_ns" --rm -i --quiet --restart=Never --image=curlimages/curl:8.11.1 \
  --overrides='{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":100,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"c","image":"curlimages/curl:8.11.1","securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}},"command":["sh","-c","for u in https://telemetry.dosu.dev/healthz https://api.openai.com https://api.anthropic.com '"$sign_in_urls"' https://'"$registry"'/v2/; do printf \"%s \" $u; curl -s -o /dev/null -m 10 -w \"%{http_code}\\n\" $u || echo 000; done"]}]}}' 2> /dev/null || true)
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

cat << EOF
H2: environment report for Dosu on EKS

AWS account ID: $account
Region: $region
EKS cluster name: $cluster
Kubernetes version: $version
Auto Mode: $([[ $auto_mode == true ]] && echo yes || echo no)
Node architectures: $archs
Load balancer controller: $lb
External Secrets Operator version: ${eso:-?}
Cluster authentication mode: $auth
Cluster endpoint: $endpoint
IAM OIDC provider ARN: ${oidc_arn:-none}
VPC ID: $vpc
VPC CIDR: $vpc_cidr
Two private subnet IDs: $subnets
Cluster security group ID: $sg
Domain: $domain
DNS plan: $dns
$([[ -n $sign_in_host ]] && echo "Sign-in host: $sign_in_host" || echo "Google Workspace domain(s): ${workspace:-?}")
Alert emails: ${alerts:-?}
First admin's email: ${first_admin:-none (the first-admin job on the day)}
Image source: $image
Egress check: $([[ -z $blocked ]] && echo pass || echo "blocked: $blocked")
Preflight: $([[ $failed == 0 ]] && echo "all required checks passed" || echo "FAILED, see above")
EOF
exit "$failed"
