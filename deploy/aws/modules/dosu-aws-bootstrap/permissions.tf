# What dosu-manager may do: what Dosu can do in this account when it assumes
# the role. Every statement is for something the installation's base and ecs modules
# manage. What the role must never do is in guardrails.tf, as explicit denies
# that win over everything here; a plan fails if a statement here allows an
# action guardrails.tf denies by name. scripts/check-actions.py checks that
# every action exists.
#
# The account is dedicated to Dosu, so where AWS can't scope an action by
# resource name (most of EC2, ECS and RDS) the statement covers the account,
# as the GCP role covers the project. Where it can, it names the installation's resources:
# its buckets, adx-* secrets, functions, log groups and roles.
#
# On EKS (runtime = "eks") the account isn't the installation's alone, and the cluster
# runs the workloads: dosu-manager gets no ECS, Lambda, Cloud Map, EFS or VPC
# creation, and eks:DescribeCluster on the one cluster. It may make security
# groups, RDS resources and certificates only tagged managed-by = adx, and
# change only those; DNS records only for eks.domain. Inside the cluster it
# is what dosu-k8s-bootstrap's Role grants.

locals {
  # On EKS, the domain dosu-manager may change Route 53 records for.
  dns_domains = local.eks ? compact([try(var.eks.domain, null)]) : []

  adx_buckets = distinct([local.state_bucket_name, local.session_bucket_name, local.search_bucket_name, "${local.name}-*"])

  manager_policies = {
    # VPC, subnets, NAT, security groups and VPC endpoints; the load balancer,
    # its certificate, WAF and DNS; Cloud Map, which ECS Service Connect uses.
    # Launching instances, VPNs, peering, traffic mirroring and snapshots are
    # denied (guardrails.tf).
    network = concat([for s in [
      {
        Sid    = "Network"
        Effect = "Allow"
        Action = [
          "ec2:Describe*",
          "ec2:GetManagedPrefixListEntries",
          "ec2:GetSecurityGroupsForVpc",
          "ec2:Create*",
          "ec2:Delete*",
          "ec2:Modify*",
          "ec2:Associate*",
          "ec2:Disassociate*",
          "ec2:Attach*",
          "ec2:Detach*",
          "ec2:Allocate*",
          "ec2:Release*",
          "ec2:Authorize*",
          "ec2:Revoke*",
          "ec2:Replace*",
          "ec2:UpdateSecurityGroupRuleDescriptions*",
        ]
        Resource = "*"
      },
      {
        Sid    = "LoadBalancing"
        Effect = "Allow"
        Action = [
          "elasticloadbalancing:*",
          "acm:*",
          "wafv2:*",
          "route53:*",
          "servicediscovery:*",
        ]
        Resource = "*"
      },
      ] : s if !local.eks], [for s in [
      {
        Sid      = "DescribeNetwork"
        Effect   = "Allow"
        Action   = ["ec2:Describe*", "ec2:GetSecurityGroupsForVpc"]
        Resource = "*"
      },
      {
        # The RDS instance's security group, in the cluster's VPC: made
        # tagged managed-by = adx, and only such groups changed afterwards,
        # so not the cluster's or another team's.
        Sid      = "CreateSecurityGroup"
        Effect   = "Allow"
        Action   = ["ec2:CreateSecurityGroup"]
        Resource = "${local.arn}:ec2:${local.in_region}:security-group/*"
        Condition = {
          StringEquals = { "aws:RequestTag/managed-by" = "adx" }
        }
      },
      {
        Sid      = "CreateSecurityGroupInVpc"
        Effect   = "Allow"
        Action   = ["ec2:CreateSecurityGroup"]
        Resource = "${local.arn}:ec2:${local.in_region}:vpc/*"
      },
      {
        Sid      = "TagNewSecurityGroup"
        Effect   = "Allow"
        Action   = ["ec2:CreateTags"]
        Resource = "${local.arn}:ec2:${local.in_region}:security-group/*"
        Condition = {
          StringEquals = { "ec2:CreateAction" = "CreateSecurityGroup" }
        }
      },
      {
        Sid    = "AdxSecurityGroups"
        Effect = "Allow"
        Action = [
          "ec2:DeleteSecurityGroup",
          "ec2:AuthorizeSecurityGroupIngress",
          "ec2:AuthorizeSecurityGroupEgress",
          "ec2:RevokeSecurityGroupIngress",
          "ec2:RevokeSecurityGroupEgress",
          "ec2:ModifySecurityGroupRules",
          "ec2:UpdateSecurityGroupRuleDescriptionsIngress",
          "ec2:UpdateSecurityGroupRuleDescriptionsEgress",
        ]
        Resource = "${local.arn}:ec2:${local.in_region}:security-group/*"
        Condition = {
          StringEquals = { "aws:ResourceTag/managed-by" = "adx" }
        }
      },
      {
        # A rule is its own resource when the request tags it.
        Sid      = "SecurityGroupRules"
        Effect   = "Allow"
        Action   = ["ec2:AuthorizeSecurityGroupIngress", "ec2:AuthorizeSecurityGroupEgress"]
        Resource = "${local.arn}:ec2:${local.in_region}:security-group-rule/*"
      },
      {
        # Retagging the installation's groups, never their managed-by tag.
        Sid      = "RetagAdxSecurityGroups"
        Effect   = "Allow"
        Action   = ["ec2:CreateTags", "ec2:DeleteTags"]
        Resource = "${local.arn}:ec2:${local.in_region}:security-group/*"
        Condition = {
          StringEquals                   = { "aws:ResourceTag/managed-by" = "adx" }
          "ForAllValues:StringNotEquals" = { "aws:TagKeys" = ["managed-by"] }
        }
      },
      {
        # The load balancer is the AWS Load Balancer Controller's:
        # dosu-manager reads it, for the DNS record and alarms.
        Sid      = "ReadLoadBalancers"
        Effect   = "Allow"
        Action   = ["elasticloadbalancing:Describe*", "acm:Describe*", "acm:List*", "acm:GetCertificate"]
        Resource = "*"
      },
      {
        # The certificate: requested tagged managed-by = adx, and only such
        # certificates changed or deleted.
        Sid      = "RequestCertificate"
        Effect   = "Allow"
        Action   = ["acm:RequestCertificate", "acm:AddTagsToCertificate"]
        Resource = "*"
        Condition = {
          StringEquals = { "aws:RequestTag/managed-by" = "adx" }
        }
      },
      {
        Sid      = "AdxCertificates"
        Effect   = "Allow"
        Action   = ["acm:DeleteCertificate", "acm:AddTagsToCertificate", "acm:RemoveTagsFromCertificate", "acm:UpdateCertificateOptions", "acm:RenewCertificate"]
        Resource = "${local.arn}:acm:${local.in_region}:certificate/*"
        Condition = {
          StringEquals                   = { "aws:ResourceTag/managed-by" = "adx" }
          "ForAllValues:StringNotEquals" = { "aws:TagKeys" = ["managed-by"] }
        }
      },
      ] : s if local.eks], flatten([for domain in local.dns_domains : [
        {
          # DNS: reading any zone, and making one for the domain (an empty zone
          # is all another team's zone could lose). Records only for the
          # domain and the names under it, such as the certificate's
          # validation records.
          Sid    = "Dns"
          Effect = "Allow"
          Action = [
            "route53:Get*",
            "route53:List*",
            "route53:CreateHostedZone",
            "route53:DeleteHostedZone",
            "route53:ChangeTagsForResource",
            "route53:AssociateVPCWithHostedZone",
            "route53:DisassociateVPCFromHostedZone",
          ]
          Resource = "*"
        },
        {
          Sid      = "DnsRecords"
          Effect   = "Allow"
          Action   = ["route53:ChangeResourceRecordSets"]
          Resource = "${local.arn}:route53:::hostedzone/*"
          Condition = {
            "ForAllValues:StringLike" = { "route53:ChangeResourceRecordSetsNormalizedRecordNames" = [domain, "*.${domain}"] }
          }
        },
    ]]))

    # ECS: the cluster, task definitions, services and the job tasks; their
    # autoscaling. Lambda: the function that runs the jobs during an apply,
    # adx-* only. ECS Exec, a shell in a running container, is denied.
    compute = concat([for s in [
      {
        Sid      = "Ecs"
        Effect   = "Allow"
        Action   = ["ecs:*", "application-autoscaling:*"]
        Resource = "*"
      },
      {
        Sid    = "JobRunner"
        Effect = "Allow"
        Action = [
          "lambda:CreateFunction",
          "lambda:DeleteFunction",
          "lambda:UpdateFunctionCode",
          "lambda:UpdateFunctionConfiguration",
          "lambda:PublishVersion",
          "lambda:InvokeFunction",
          "lambda:Get*",
          "lambda:List*",
          "lambda:TagResource",
          "lambda:UntagResource",
          "lambda:PutFunctionConcurrency",
          "lambda:DeleteFunctionConcurrency",
        ]
        Resource = "${local.arn}:lambda:${local.in_region}:function:${local.name}-*"
      },
      {
        Sid      = "ListFunctions"
        Effect   = "Allow"
        Action   = ["lambda:ListFunctions", "lambda:GetAccountSettings"]
        Resource = "*"
      },
      ] : s if !local.eks], [for s in [
      {
        # The cluster's endpoint and certificate, to reach its API as the
        # access entry's user. Not the cluster's settings. In pull mode there
        # is no access entry, so no reason to find the cluster either.
        Sid      = "Cluster"
        Effect   = "Allow"
        Action   = ["eks:DescribeCluster"]
        Resource = local.eks_cluster
      },
    ] : s if local.eks && !try(var.eks.pull_mode, false)])

    # RDS and EFS. Connecting to the database, exporting it, sharing its
    # snapshots and reading its log files are denied; so is mounting EFS.
    # On EKS, where the account is shared: reading any, but making only RDS
    # resources tagged managed-by = adx and changing only those.
    data = concat([for s in [
      {
        Sid      = "DescribeDatabases"
        Effect   = "Allow"
        Action   = ["rds:Describe*", "rds:ListTagsForResource"]
        Resource = "*"
      },
      {
        Sid      = "CreateDatabases"
        Effect   = "Allow"
        Action   = ["rds:CreateDBInstance", "rds:CreateDBSubnetGroup", "rds:CreateDBParameterGroup", "rds:AddTagsToResource"]
        Resource = "*"
        Condition = {
          StringEquals = { "aws:RequestTag/managed-by" = "adx" }
        }
      },
      {
        Sid      = "AdxDatabases"
        Effect   = "Allow"
        Action   = ["rds:*"]
        Resource = "*"
        Condition = {
          StringEquals                   = { "aws:ResourceTag/managed-by" = "adx" }
          "ForAllValues:StringNotEquals" = { "aws:TagKeys" = ["managed-by"] }
        }
      },
      ] : s if local.eks], [for s in [
      {
        Sid      = "Databases"
        Effect   = "Allow"
        Action   = ["rds:*", "elasticfilesystem:*"]
        Resource = "*"
      },
    ] : s if !local.eks])

    # S3: the installation's buckets and their settings, and the objects of the state
    # bucket only. Secrets Manager: see which secrets exist and whether they
    # have values. The bootstrap creates the secrets and dosu-manager can't
    # write one, so Dosu can neither read a value nor choose one.
    storage = [
      {
        Sid      = "Buckets"
        Effect   = "Allow"
        Action   = ["s3:CreateBucket", "s3:DeleteBucket", "s3:ListBucket", "s3:Get*", "s3:Put*"]
        Resource = [for b in local.adx_buckets : "${local.arn}:s3:::${b}"]
      },
      {
        Sid      = "ListBuckets"
        Effect   = "Allow"
        Action   = ["s3:ListAllMyBuckets", "s3:GetAccountPublicAccessBlock"]
        Resource = "*"
      },
      {
        Sid      = "State"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = "${local.arn}:s3:::${local.state_bucket_name}/*"
      },
      {
        Sid      = "SecretsMetadata"
        Effect   = "Allow"
        Action   = ["secretsmanager:DescribeSecret", "secretsmanager:ListSecretVersionIds", "secretsmanager:GetResourcePolicy"]
        Resource = "${local.arn}:secretsmanager:${local.in_region}:secret:${local.name}-*"
      },
      {
        Sid      = "ListSecrets"
        Effect   = "Allow"
        Action   = ["secretsmanager:ListSecrets"]
        Resource = "*"
      },
      {
        # Dosu puts the license key it issued straight in, so it never
        # passes through you. Writing only: reading it is still denied.
        Sid      = "WriteLicenseKey"
        Effect   = "Allow"
        Action   = ["secretsmanager:PutSecretValue"]
        Resource = aws_secretsmanager_secret.this["ADX_LICENSE_KEY"].arn
      },
    ]

    # Log groups (create, retention, metric filters; reading log events is
    # denied), alarms and dashboards, and the alarms' SNS topic.
    observability = [
      {
        Sid    = "LogGroups"
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:DeleteLogGroup",
          "logs:PutRetentionPolicy",
          "logs:DeleteRetentionPolicy",
          "logs:PutMetricFilter",
          "logs:DeleteMetricFilter",
          "logs:TagResource",
          "logs:UntagResource",
          "logs:ListTagsForResource",
          "logs:TagLogGroup",
          "logs:UntagLogGroup",
          "logs:ListTagsLogGroup",
          "logs:AssociateKmsKey",
          "logs:DisassociateKmsKey",
        ]
        Resource = [
          "${local.arn}:logs:${local.in_region}:log-group:${local.log_group_prefix}*",
          "${local.arn}:logs:${local.in_region}:log-group:/aws/lambda/${local.name}-*",
          "${local.arn}:logs:${local.in_region}:log-group:/aws/ecs/containerinsights/${local.cluster_name}/*",
        ]
      },
      {
        Sid      = "DescribeLogs"
        Effect   = "Allow"
        Action   = ["logs:DescribeLogGroups", "logs:DescribeMetricFilters"]
        Resource = "*"
      },
      {
        # Alarms and dashboards, and reading metrics, which are numbers.
        # Not CloudWatch's access grants, which share data with other
        # accounts.
        Sid    = "Metrics"
        Effect = "Allow"
        Action = [
          "cloudwatch:*Alarm*",
          "cloudwatch:*Dashboard*",
          "cloudwatch:*AnomalyDetector*",
          "cloudwatch:Describe*",
          "cloudwatch:GetMetric*",
          "cloudwatch:ListMetrics",
          "cloudwatch:TagResource",
          "cloudwatch:UntagResource",
          "cloudwatch:ListTagsForResource",
        ]
        Resource = "*"
      },
      {
        Sid    = "AlarmTopic"
        Effect = "Allow"
        Action = [
          "sns:CreateTopic",
          "sns:DeleteTopic",
          "sns:GetTopicAttributes",
          "sns:SetTopicAttributes",
          "sns:Subscribe",
          "sns:Unsubscribe",
          "sns:GetSubscriptionAttributes",
          "sns:SetSubscriptionAttributes",
          "sns:ListSubscriptionsByTopic",
          "sns:TagResource",
          "sns:UntagResource",
          "sns:ListTagsForResource",
        ]
        Resource = "${local.arn}:sns:${local.in_region}:${local.name}-*"
      },
      {
        Sid      = "ListTopics"
        Effect   = "Allow"
        Action   = ["sns:ListTopics"]
        Resource = "*"
      },
    ]

    # IAM: hand the bootstrap's roles to ECS tasks and the job runner, and
    # create the service-linked roles ECS, the load balancer, RDS and EFS need
    # on first use. No other IAM change (guardrails.tf). KMS: describe the
    # key, and use it only through the services that store the installation's data.
    access = concat(
      [for s in [
        {
          Sid      = "PassRuntimeRoles"
          Effect   = "Allow"
          Action   = ["iam:PassRole"]
          Resource = concat([for r in aws_iam_role.task : r.arn], [for r in aws_iam_role.execution : r.arn])
          Condition = {
            StringEquals = { "iam:PassedToService" = "ecs-tasks.amazonaws.com" }
          }
        },
        {
          Sid       = "PassJobRunnerRole"
          Effect    = "Allow"
          Action    = ["iam:PassRole"]
          Resource  = one(aws_iam_role.job_runner[*].arn)
          Condition = { StringEquals = { "iam:PassedToService" = "lambda.amazonaws.com" } }
        },
      ] : s if !local.eks],
      [
        {
          Sid      = "ReadAdxRoles"
          Effect   = "Allow"
          Action   = ["iam:GetRole", "iam:ListRolePolicies", "iam:ListAttachedRolePolicies", "iam:GetRolePolicy"]
          Resource = "${local.arn}:iam::${local.account_id}:role/${local.name}-*"
        },
        {
          # ACM protects a certificate's private key with its own AWS managed
          # key, and needs a grant on it from whoever requests the
          # certificate. Grants for AWS resources only, through ACM only.
          Sid      = "AcmKeyGrants"
          Effect   = "Allow"
          Action   = ["kms:CreateGrant", "kms:DescribeKey"]
          Resource = "*"
          Condition = {
            StringEquals = { "kms:ViaService" = "acm.${local.region}.amazonaws.com" }
            Bool         = { "kms:GrantIsForAWSResource" = "true" }
          }
        },
        {
          Sid      = "ServiceLinkedRoles"
          Effect   = "Allow"
          Action   = ["iam:CreateServiceLinkedRole"]
          Resource = "*"
          Condition = {
            StringEquals = { "iam:AWSServiceName" = local.service_linked_roles }
          }
        },
      ],
      [for s in [
        {
          Sid      = "DescribeKey"
          Effect   = "Allow"
          Action   = ["kms:DescribeKey"]
          Resource = local.kms_key_arn
        },
        {
          Sid      = "UseKeyThroughServices"
          Effect   = "Allow"
          Action   = ["kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:CreateGrant"]
          Resource = local.kms_key_arn
          Condition = {
            StringEquals = { "kms:ViaService" = local.manager_kms_services }
          }
        },
        {
          # Encrypting the license key's new value, for that secret only.
          # PutSecretValue on a secret under a customer-managed key needs
          # Decrypt as well; reading the secret stays denied.
          Sid      = "EncryptLicenseKey"
          Effect   = "Allow"
          Action   = ["kms:Decrypt", "kms:GenerateDataKey"]
          Resource = local.kms_key_arn
          Condition = {
            StringEquals = {
              "kms:ViaService"                  = "secretsmanager.${local.region}.amazonaws.com"
              "kms:EncryptionContext:SecretARN" = aws_secretsmanager_secret.this["ADX_LICENSE_KEY"].arn
            }
          }
        },
      ] : s if local.use_kms],
    )
  }

  service_linked_roles = local.eks ? ["rds.amazonaws.com"] : [
    "ecs.amazonaws.com",
    "ecs.application-autoscaling.amazonaws.com",
    "elasticloadbalancing.amazonaws.com",
    "rds.amazonaws.com",
    "elasticfilesystem.amazonaws.com",
  ]

  # The services that use the key on dosu-manager's behalf: S3 for the state
  # and session buckets, RDS and EFS for their storage.
  manager_kms_services = [for s in ["s3", "rds", "elasticfilesystem"] : "${s}.${local.region}.amazonaws.com"]
}
