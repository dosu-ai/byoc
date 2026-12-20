#!/usr/bin/env bash
# Checks an AWS account for Dosu on ECS, and writes the customer's handoff to
# Dosu.
#
#   ecs-preflight.sh before --domain ADX_DOMAIN [options]
#     Before the bootstrap: checks the account, its quotas, its network and
#     DNS, and prints H2, the environment report, ready to send.
#   ecs-preflight.sh after --bootstrap-dir DIR
#     After the bootstrap: checks the secrets you fill have values, writes
#     dosu-bootstrap.json, and prints H5. --bootstrap-stack STACK instead of
#     --bootstrap-dir if you deployed it as the CloudFormation stack STACK.
#   --name NAME: the bootstrap's name, which the names checked for start with:
#     dosu unless you set the bootstrap's name.
#
# Run it as the account's admin (not the root user), in the region Dosu will
# run in. It only reads: it changes nothing. Checks go to stderr; the
# handoff message to stdout:
#
#   ./ecs-preflight.sh before --region us-west-2 --domain dosu.example.com > h2.txt
#
# ADX_SIGN_IN=saml: people sign in through a SAML provider (oidc.provider
# "saml"), which has no client, so the Google and OpenID Connect clients'
# empty secrets are not failures.
# ADX_MODEL_KEYS lists the model API keys the installation reads (its llm
# api_keys), default "OPENAI_API_KEY ANTHROPIC_API_KEY"; on Bedrock or Vertex
# AI set it empty, and the others' empty secrets are not failures.
# Needs bash, the AWS CLI v2 and jq (and tofu or terraform for "after").
# Exits 1 if a required check fails.
set -euo pipefail

# Whether $1 is a model API key the installation doesn't read (ADX_MODEL_KEYS).
unused_model_key() {
  case $1 in OPENAI_API_KEY | ANTHROPIC_API_KEY | OPENROUTER_API_KEY | AZURE_AI_FOUNDRY_API_KEY) ;; *) return 1 ;; esac
  [[ " ${ADX_MODEL_KEYS-OPENAI_API_KEY ANTHROPIC_API_KEY} " != *" $1 "* ]]
}

usage() { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

mode=${1:-}
[[ $mode == before || $mode == after ]] || usage 1
shift

domain="" dns="delegate" alerts="" workspace="" image="ghcr.io" first_admin=""
ingress="external" vpc="" subnets="" bootstrap_dir="" bootstrap_stack="" install_name="dosu"
region=${AWS_REGION:-${AWS_DEFAULT_REGION:-}}
while (($#)); do
  case $1 in -h | --help) usage ;; esac
  (($# >= 2)) || { echo "$1 needs a value" >&2; usage 1; }
  case $1 in
    --region) region=$2 ;;
    --domain) domain=$2 ;;
    --dns) dns=$2 ;; # zone:ZONE_ID | delegate | dosu
    --ingress) ingress=$2 ;; # external | internal
    --vpc) vpc=$2 ;;
    --private-subnets) subnets=$2 ;;
    --alert-emails) alerts=$2 ;;
    --workspace-domains) workspace=$2 ;;
    --first-admin-email) first_admin=$2 ;;
    --image-source) image=$2 ;;
    --bootstrap-dir) bootstrap_dir=$2 ;;
    --bootstrap-stack) bootstrap_stack=$2 ;;
    --name) install_name=$2 ;;
    *) echo "unknown option: $1" >&2; usage 1 ;;
  esac
  shift 2
done
[[ -n $region ]] || region=$(aws configure get region || true)
[[ -n $region ]] || { echo "--region (or AWS_REGION) is required" >&2; exit 1; }
export AWS_REGION=$region AWS_PAGER=""

failed=0
ok() { printf '  ok    %s\n' "$*" >&2; }
warn() { printf '  warn  %s\n' "$*" >&2; }
fail() { printf '  FAIL  %s\n' "$*" >&2; failed=1; }

for tool in aws jq; do
  command -v "$tool" > /dev/null || { echo "$tool is required" >&2; exit 1; }
done

identity=$(aws sts get-caller-identity --output json) || { echo "no AWS credentials: sign in as the account's admin first" >&2; exit 1; }
account=$(jq -r .Account <<< "$identity")
caller=$(jq -r .Arn <<< "$identity")

after() {
  [[ -n $bootstrap_dir || -n $bootstrap_stack ]] || { echo "--bootstrap-dir or --bootstrap-stack is required" >&2; exit 1; }
  echo "Checking the bootstrap in $account/$region" >&2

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

  if [[ $(jq -r .runtime <<< "$out") == ecs ]]; then ok "the bootstrap is for ECS"; else fail "the bootstrap was applied with runtime $(jq -r .runtime <<< "$out"), not ecs"; fi
  if [[ $(jq -r .account_id <<< "$out") == "$account" && $(jq -r .region <<< "$out") == "$region" ]]; then
    ok "the bootstrap is in $account/$region"
  else
    fail "the bootstrap is in $(jq -r .account_id <<< "$out")/$(jq -r .region <<< "$out"), but you're checking $account/$region"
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
      --query '[length(keys(VersionIdsToStages || `{}`)), LastChangedDate]' --output text 2> /dev/null || true)
    if [[ -z $versions ]]; then
      fail "couldn't describe $secret (secretsmanager:DescribeSecret)"
    elif [[ $versions == 0 ]]; then
      # The sign-in client's secret: Google's or another provider's, one of
      # the two (below).
      case $name in
        GOOGLE_CLIENT_SECRET | OIDC_CLIENT_SECRET) ;;
        *) fail "$secret has no value: ECS won't start a task that reads it" ;;
      esac
    else
      ok "$secret set $changed"; set_list+="$secret $changed; "
      case $name in GOOGLE_CLIENT_SECRET | OIDC_CLIENT_SECRET) sign_in=$secret ;; esac
    fi
  done
  [[ -n $sign_in || ${ADX_SIGN_IN-} == saml ]] || fail "neither the Google nor the OpenID Connect client's secret has a value: fill the one for the identity provider people sign in through (with a SAML provider, run this with ADX_SIGN_IN=saml)"

  local role
  role=$(jq -r .manager_role_arn <<< "$out")
  if aws iam get-role --role-name "${role##*/}" --query 'Role.AssumeRolePolicyDocument' --output json \
    | jq -e '[.Statement[] | select(.Effect == "Allow" and .Action == "sts:AssumeRole" and .Condition.StringEquals["sts:ExternalId"])] | length > 0' > /dev/null; then
    ok "Dosu may assume ${role##*/} with the external ID"
  else
    fail "${role##*/} doesn't let Dosu in: is dosu_access false?"
  fi

  local bpa
  bpa=$(aws s3control get-public-access-block --account-id "$account" --query 'PublicAccessBlockConfiguration.RestrictPublicBuckets' --output text 2> /dev/null || true)
  if [[ $bpa == True ]]; then
    ok "account-wide S3 Block Public Access is on"
  else
    warn "account-wide S3 Block Public Access is off: the installation's buckets block public access each, but nothing stops another bucket here going public. aws s3control put-public-access-block --account-id $account --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
  fi

  ((failed == 0)) || { echo "Fix the failures above, then run this again." >&2; exit 1; }
  cat << EOF
H5: bootstrap done

Attached: dosu-bootstrap.json
manager_role_arn: $role
state_bucket: $(jq -r .state_bucket <<< "$out")
KMS key: $(jq -r '.kms_key_arn // "AWS managed keys"' <<< "$out")
Provided secrets set: ${set_list%; }
Model keys the installation reads (ADX_MODEL_KEYS): $(model_keys_report)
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
echo "Checking $account/$region for Dosu on ECS" >&2

# --- Who's running it, and the account ------------------------------------

if [[ $caller == *:root ]]; then
  fail "signed in as the root user: sign in as an admin IAM user or role instead"
else
  ok "signed in as $caller"
fi

org=$(aws organizations describe-organization --query Organization.Id --output text 2> /dev/null || true)
if [[ -n $org && $org != None ]]; then ok "in AWS Organization $org"; else warn "not in an AWS Organization (or can't tell): a member account of yours, dedicated to Dosu, is best"; org="none"; fi

# The manager role's EC2, ECS and RDS permissions cover the account wherever AWS
# can't scope them by name, so Dosu should have the account to itself.
others=()
# shellcheck disable=SC2016 # backticks are JMESPath literals
n=$(aws ec2 describe-vpcs --filters Name=is-default,Values=false --query "length(Vpcs[?VpcId!=\`${vpc:-none}\`])" --output text)
((n == 0)) || others+=("$n VPC(s) besides the default")
n=$(aws ec2 describe-instances --filters Name=instance-state-name,Values=pending,running,stopping,stopped --query 'length(Reservations[].Instances[])' --output text)
((n == 0)) || others+=("$n EC2 instance(s)")
n=$(aws rds describe-db-instances --query 'length(DBInstances)' --output text)
((n == 0)) || others+=("$n RDS instance(s)")
n=$(aws ecs list-clusters --query 'length(clusterArns)' --output text)
((n == 0)) || others+=("$n ECS cluster(s)")
n=$(aws lambda list-functions --query 'length(Functions)' --output text)
((n == 0)) || others+=("$n Lambda function(s)")
if ((${#others[@]} == 0)); then
  ok "the account is empty in $region: dedicated to Dosu"
  dedicated=yes
else
  joined=$(printf '%s, ' "${others[@]}"); joined=${joined%, }
  warn "the account isn't empty in $region ($joined): $install_name-manager may change EC2, ECS and RDS resources account-wide, so use an account dedicated to Dosu"
  dedicated="no: $joined"
fi

# --- Names the bootstrap and the stacks take -------------------------------

clashes=0
clash() { fail "$1 exists already: $2"; clashes=1; }
aws iam get-role --role-name "$install_name-manager" > /dev/null 2>&1 && clash "the IAM role $install_name-manager" "a bootstrap was applied here before; apply that configuration again instead, or remove it"
existing=$(aws secretsmanager list-secrets --include-planned-deletion --filters Key=name,Values="$install_name-" \
  --query 'SecretList[].[Name, DeletedDate]' --output text 2> /dev/null || true)
if [[ -n $existing ]]; then
  deleted=$(awk '$2 != "None" {print $1}' <<< "$existing" | paste -sd, -)
  live=$(awk '$2 == "None" {print $1}' <<< "$existing" | paste -sd, -)
  [[ -z $live ]] || { fail "secrets named $install_name-* exist already ($live): remove them, or apply the bootstrap that made them"; clashes=1; }
  [[ -z $deleted ]] || clashes=1
  [[ -z $deleted ]] || fail "secrets named $install_name-* are scheduled for deletion ($deleted): the bootstrap can't create them until they go. Restore them (aws secretsmanager restore-secret --secret-id NAME) and import them, or delete them now (aws secretsmanager delete-secret --secret-id NAME --force-delete-without-recovery)"
fi
bucket="$install_name-tofu-state-$account-$region"
aws s3api head-bucket --bucket "$bucket" > /dev/null 2>&1 && clash "the bucket $bucket" "an earlier bootstrap's state bucket"
aws kms describe-key --key-id "alias/$install_name" > /dev/null 2>&1 && warn "the KMS alias alias/$install_name exists already: with create_kms_key the bootstrap can't make it; use kms_key_arn instead"
# shellcheck disable=SC2016 # backticks are JMESPath literals
aws ecs describe-clusters --clusters "$install_name" --query 'clusters[?status==`ACTIVE`].clusterName' --output text 2> /dev/null | grep -qx "$install_name" && clash "the ECS cluster $install_name" "The installation's app stack makes it"
aws rds describe-db-instances --db-instance-identifier "$install_name-postgres" > /dev/null 2>&1 && clash "the RDS instance $install_name-postgres" "The installation's platform stack makes it"
((clashes)) || ok "nothing named $install_name yet (role, secrets, bucket, cluster, database)"

# --- Quotas ----------------------------------------------------------------

quota() { aws service-quotas get-service-quota --service-code "$1" --quota-code "$2" --query Quota.Value --output text 2> /dev/null | cut -d. -f1 || true; }

# The installation's tasks at their default sizes take about 10 vCPU; an upgrade starts
# new tasks before stopping old ones, and the dashboard, auth and seshi
# scale out under load. Fargate's default quota in a new account is lower.
fargate=$(quota fargate L-3032A538)
if [[ -z $fargate ]]; then
  warn "couldn't read the Fargate On-Demand vCPU quota (service-quotas:GetServiceQuota)"
  fargate="?"
elif ((fargate < 12)); then
  fail "Fargate On-Demand vCPU quota is $fargate: Dosu needs 12 at least, 20 with room to scale. aws service-quotas request-service-quota-increase --service-code fargate --quota-code L-3032A538 --desired-value 20"
elif ((fargate < 20)); then
  warn "Fargate On-Demand vCPU quota is $fargate: enough to run, not to scale out (20 recommended)"
else
  ok "Fargate On-Demand vCPU quota $fargate"
fi

# --- Network ---------------------------------------------------------------

case $ingress in
  external) ok "ingress external: an internet-facing load balancer" ;;
  internal) ok "ingress internal: a load balancer on private addresses, reached from your network" ;;
  *) fail "--ingress must be external or internal, not $ingress" ;;
esac

# Where a subnet's default route goes: its own route table's, else the VPC's
# main one's.
default_route() {
  local rt
  rt=$(aws ec2 describe-route-tables --filters "Name=association.subnet-id,Values=$1" --query 'RouteTables[0].RouteTableId' --output text)
  [[ $rt == None || -z $rt ]] && rt=$2
  # shellcheck disable=SC2016 # backticks are JMESPath literals
  aws ec2 describe-route-tables --route-table-ids "$rt" \
    --query 'RouteTables[0].Routes[?DestinationCidrBlock==`0.0.0.0/0`] | [0].[GatewayId, NatGatewayId, TransitGatewayId, NetworkInterfaceId] | [?@ != null] | [0]' --output text
}

vpc_cidr=""
if [[ -z $vpc ]]; then
  # Dosu makes its own VPC, with one NAT gateway and its Elastic IP.
  vpcs=$(aws ec2 describe-vpcs --query 'length(Vpcs)' --output text)
  vpc_quota=$(quota vpc L-F678F1CE)
  if [[ -n $vpc_quota ]] && ((vpcs >= vpc_quota)); then fail "$vpcs VPCs of a quota of $vpc_quota: Dosu makes one more"; else ok "room for the installation's VPC ($vpcs of ${vpc_quota:-?})"; fi
  eips=$(aws ec2 describe-addresses --query 'length(Addresses)' --output text)
  eip_quota=$(quota ec2 L-0263D0A3)
  if [[ -n $eip_quota ]] && ((eips >= eip_quota)); then fail "$eips Elastic IPs of a quota of $eip_quota: the installation's NAT gateway needs one"; else ok "room for the NAT gateway's Elastic IP ($eips of ${eip_quota:-?})"; fi
  overlap=$(aws ec2 describe-vpcs --query 'Vpcs[].CidrBlock' --output text | tr '\t' '\n' | grep -c '^10\.30\.' || true)
  ((overlap == 0)) || warn "a VPC here already uses 10.30.0.0/16, the installation's default: tell Dosu if you'll peer them (platform.vpc_cidr)"
  network="Its own VPC (10.30.0.0/16), NAT in one zone"
  vpc_cidr="10.30.0.0/16"
else
  # Your VPC (a landing zone): the installation's tasks and RDS go in two private subnets
  # with a way out through your NAT or firewall.
  vpc_cidr=$(aws ec2 describe-vpcs --vpc-ids "$vpc" --query 'Vpcs[0].CidrBlock' --output text 2> /dev/null || true)
  if [[ -z $vpc_cidr || $vpc_cidr == None ]]; then
    fail "VPC $vpc doesn't exist in $region (or isn't shared with this account)"
  else
    ok "VPC $vpc ($vpc_cidr)"
    if [[ -z $subnets ]]; then
      # Subnets whose default route isn't an internet gateway, one per zone.
      main=$(aws ec2 describe-route-tables --filters "Name=vpc-id,Values=$vpc" Name=association.main,Values=true \
        --query 'RouteTables[0].RouteTableId' --output text)
      subnets=$(aws ec2 describe-subnets --filters "Name=vpc-id,Values=$vpc" --query 'Subnets[].[AvailabilityZone,SubnetId]' --output text \
        | while read -r az id; do
          [[ $(default_route "$id" "$main") == igw-* ]] || echo "$az $id"
        done | sort -u -k1,1 | head -2 | awk '{print $2}' | paste -sd, -)
    fi
    azs=""
    # shellcheck disable=SC2086 # one argument per subnet
    [[ -z $subnets ]] || azs=$(aws ec2 describe-subnets --subnet-ids ${subnets//,/ } --query 'Subnets[].[VpcId,AvailabilityZone]' --output text 2> /dev/null || true)
    if [[ -n $azs && $(awk '{print $2}' <<< "$azs" | sort -u | grep -c .) -ge 2 && $(awk '{print $1}' <<< "$azs" | sort -u) == "$vpc" ]]; then
      ok "private subnets $subnets, in two zones"
    else
      fail "need two private subnets of $vpc in different zones: pass --private-subnets subnet-…,subnet-…"
    fi
    warn "your network gives Dosu its way out: allow the hosts listed in the guide (telemetry.dosu.dev, the LLM APIs, the identity provider people sign in through, the image registry, AWS's APIs)"
  fi
  network="$vpc ($vpc_cidr), private subnets ${subnets:-?}"
fi

# --- DNS -------------------------------------------------------------------

case $dns in
  zone:* | delegate) ;;
  dosu) ok "The installation's domain $domain is Dosu's: Dosu makes its zone here and delegates to it" ;;
  *) fail "--dns must be zone:ZONE_ID, delegate or dosu, not $dns" ;;
esac
if [[ $dns == zone:* ]]; then
  zone=${dns#zone:}
  zname=$(aws route53 get-hosted-zone --id "$zone" --query HostedZone.Name --output text 2> /dev/null || true)
  if [[ -n $zname && ("$domain." == "$zname" || "$domain." == *".$zname") ]]; then ok "zone $zone ($zname) holds $domain"; else fail "zone $zone doesn't hold $domain"; fi
fi
if [[ $ingress == internal && $dns != zone:* ]]; then
  warn "with ingress internal, the installation's name must resolve where your people are: usually a private zone of yours (--dns zone:…)"
fi

# --- The image, the account's S3 setting, the first admin -----------------

if [[ $image == *.dkr.ecr.* ]]; then
  repo=${image#*/}
  if [[ ${image%%.*} != "$account" ]]; then
    warn "$image is in another account's ECR: its repository policy must let this account pull"
  elif aws ecr describe-repositories --repository-names "$repo" > /dev/null 2>&1; then
    ok "ECR repository $repo"
  else
    fail "no ECR repository $repo in $account/$region: the guide's mirror step makes it"
  fi
fi

bpa=$(aws s3control get-public-access-block --account-id "$account" --query 'PublicAccessBlockConfiguration.RestrictPublicBuckets' --output text 2> /dev/null || echo off)
[[ $bpa == True ]] && bpa=on || bpa=off
ok "account-wide S3 Block Public Access is $bpa (the bootstrap turns it on unless block_public_s3 = false)"

if [[ -n $first_admin ]]; then
  first_admin=$(tr '[:upper:]' '[:lower:]' <<< "$first_admin")
  if [[ ! $first_admin =~ ^[^@[:space:]]+@[^@[:space:]]+$ ]]; then
    fail "--first-admin-email $first_admin isn't an email address"
  elif [[ -n $workspace && ",$(tr -d ' ' <<< "${workspace}" | tr '[:upper:]' '[:lower:]')," != *",${first_admin#*@},"* ]]; then
    warn "$first_admin isn't in the Workspace domain(s) $workspace, so Google won't let it sign in to an Internal client"
  else
    ok "the first admin will be $first_admin"
  fi
fi

((failed == 0)) || echo "Fix the failures above, then run this again." >&2

cat << EOF
H2: environment report for Dosu on ECS

AWS account ID: $account
Region: $region
AWS Organization: $org
Dedicated to Dosu: $dedicated
Fargate On-Demand vCPU quota: $fargate
Ingress: $ingress
Network: $network
Domain: $domain
DNS plan: $dns
Google Workspace domain(s): ${workspace:-?}
Alert emails: ${alerts:-?}
First admin's email: ${first_admin:-none (the first-admin job on the day)}
Image source: $image
Account-wide S3 Block Public Access: $bpa
Preflight: $([[ $failed == 0 ]] && echo "all required checks passed" || echo "FAILED, see above")
EOF
exit "$failed"
