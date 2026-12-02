# What adx-manager must never do, as explicit denies. In IAM a deny wins over
# every allow, so these hold whatever permissions.tf grants, and a plan fails
# if permissions.tf allows one of these actions by name (main.tf).

locals {
  guardrail_policies = {
    # Your data: in buckets, secrets, the database, EFS and logs.
    data = [
      {
        # Session data: no object in any bucket but the state bucket. Listing
        # stays: S3 checks a bucket exists with ListBucket's permission, so
        # Dosu can see the names of the session bucket's objects, not read
        # them.
        Sid    = "NoObjects"
        Effect = "Deny"
        Action = [
          "s3:GetObject*",
          "s3:PutObject*",
          "s3:DeleteObject*",
          "s3:RestoreObject",
          "s3:ReplicateObject",
          "s3:ReplicateDelete",
          "s3:ReplicateTags",
          "s3:ObjectOwnerOverrideToBucketOwner",
          "s3:BypassGovernanceRetention",
        ]
        NotResource = ["${local.arn}:s3:::${local.state_bucket_name}/*"]
      },
      {
        # Granting anyone access to a bucket, making one public, or sending
        # its objects or their names elsewhere.
        Sid    = "NoBucketAccess"
        Effect = "Deny"
        Action = [
          "s3:PutBucketPolicy",
          "s3:DeleteBucketPolicy",
          "s3:PutBucketAcl",
          "s3:PutAccountPublicAccessBlock",
          "s3:PutAccessPointPolicy*",
          "s3:PutAccessPointPublicAccessBlock",
          "s3:CreateAccessPoint*",
          "s3:CreateAccessGrant*",
          "s3:PutMultiRegionAccessPointPolicy",
          "s3:PutReplicationConfiguration",
          "s3:PutInventoryConfiguration",
          "s3:PutBucketNotification",
          "s3:CreateJob",
        ]
        Resource = "*"
      },
      {
        # Secret values, choosing them, and granting anyone access to them.
        # The bootstrap creates every secret; ADX's jobs and you fill them.
        Sid    = "NoSecretValues"
        Effect = "Deny"
        Action = [
          "secretsmanager:GetSecretValue",
          "secretsmanager:BatchGetSecretValue",
          "secretsmanager:UpdateSecret",
          "secretsmanager:UpdateSecretVersionStage",
          "secretsmanager:CreateSecret",
          "secretsmanager:DeleteSecret",
          "secretsmanager:RestoreSecret",
          "secretsmanager:RotateSecret",
          "secretsmanager:CancelRotateSecret",
          "secretsmanager:PutResourcePolicy",
          "secretsmanager:DeleteResourcePolicy",
          "secretsmanager:ReplicateSecretToRegions",
          "secretsmanager:AcceptCrossAccountReplication",
          "secretsmanager:AssociateCrossAccountReplica",
        ]
        Resource = "*"
      },
      {
        # Writing a secret's value, except the license key's: Dosu issues
        # the key, so it knows it anyway, and writing it can only break the
        # installation, not reveal anything. It still can't read it.
        Sid         = "NoSecretWrites"
        Effect      = "Deny"
        Action      = ["secretsmanager:PutSecretValue"]
        NotResource = [aws_secretsmanager_secret.this["ADX_LICENSE_KEY"].arn]
      },
      {
        # The database's contents: signing in, the Data API, exports, sharing
        # snapshots with another account, zero-ETL copies and its log files,
        # which can hold queries. rds:ModifyDBInstance can still set the
        # master password: AWS has no way to allow resizing an instance but
        # not that (README, "What still rests on other controls").
        Sid    = "NoDatabaseContents"
        Effect = "Deny"
        Action = [
          "rds-db:connect",
          "rds-data:*",
          "rds:StartExportTask",
          "rds:ModifyDBSnapshotAttribute",
          "rds:ModifyDBClusterSnapshotAttribute",
          "rds:CreateIntegration",
          "rds:EnableHttpEndpoint",
          "rds:DownloadDBLogFilePortion",
          "rds:DownloadCompleteDBLogFile",
        ]
        Resource = "*"
      },
      {
        # /data, if it's on EFS: mounting it, and granting anyone access.
        Sid    = "NoFileSystemContents"
        Effect = "Deny"
        Action = [
          "elasticfilesystem:ClientMount",
          "elasticfilesystem:ClientWrite",
          "elasticfilesystem:ClientRootAccess",
          "elasticfilesystem:PutFileSystemPolicy",
          "elasticfilesystem:DeleteFileSystemPolicy",
        ]
        Resource = "*"
      },
      {
        # Logs can hold your data. Reading them, querying them, exporting them
        # or streaming them elsewhere. A customer who wants Dosu to read logs
        # attaches CloudWatchLogsReadOnlyAccess to adx-manager and removes
        # this statement's actions from it.
        Sid    = "NoLogContents"
        Effect = "Deny"
        Action = [
          "logs:GetLogEvents",
          "logs:FilterLogEvents",
          "logs:GetLogRecord",
          "logs:StartQuery",
          "logs:GetQueryResults",
          "logs:StartLiveTail",
          "logs:Unmask",
          "logs:CreateExportTask",
          "logs:PutSubscriptionFilter",
          "logs:PutDestination*",
          "logs:PutDelivery*",
          "logs:CreateDelivery",
          "logs:PutResourcePolicy",
          "logs:PutAccountPolicy",
          "logs:PutDataProtectionPolicy",
          "logs:DeleteDataProtectionPolicy",
        ]
        Resource = "*"
      },
    ]

    # Identities, keys, shells and the account itself.
    control = [
      {
        # IAM: no roles, users, keys or policies, and no changes to them. It
        # may only pass the bootstrap's roles (permissions.tf).
        Sid    = "NoIam"
        Effect = "Deny"
        Action = [
          "iam:CreateRole",
          "iam:CreateUser",
          "iam:CreateGroup",
          "iam:CreateAccessKey",
          "iam:CreateLoginProfile",
          "iam:CreatePolicy*",
          "iam:CreateInstanceProfile",
          "iam:CreateOpenIDConnectProvider",
          "iam:CreateSAMLProvider",
          "iam:CreateServiceSpecificCredential",
          "iam:Put*",
          "iam:Attach*",
          "iam:Detach*",
          "iam:Update*",
          "iam:Add*",
          "iam:Remove*",
          "iam:SetDefaultPolicyVersion",
          "iam:Tag*",
          "iam:Untag*",
          "iam:Upload*",
          "iam:DeleteRole*",
          "iam:DeletePolicy*",
          "iam:DeleteUser*",
          "iam:DeleteAccessKey",
          "sts:AssumeRole",
          "sts:AssumeRoleWithSAML",
          "sts:AssumeRoleWithWebIdentity",
          "sts:GetFederationToken",
        ]
        Resource = "*"
      },
      {
        # Keys: never administer one, and use one only through the services
        # that store ADX's data (permissions.tf), never directly to decrypt.
        Sid    = "NoKeyAdministration"
        Effect = "Deny"
        Action = [
          "kms:CreateKey",
          "kms:PutKeyPolicy",
          "kms:ScheduleKeyDeletion",
          "kms:DisableKey",
          "kms:DisableKeyRotation",
          "kms:ImportKeyMaterial",
          "kms:DeleteImportedKeyMaterial",
          "kms:ReplicateKey",
          "kms:UpdatePrimaryRegion",
        ]
        Resource = "*"
      },
      {
        # ACM's grant (permissions.tf) is the one use outside ADX's key.
        Sid       = "NoDirectKeyUse"
        Effect    = "Deny"
        Action    = ["kms:Decrypt", "kms:Encrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:CreateGrant"]
        Resource  = "*"
        Condition = { StringNotEquals = { "kms:ViaService" = concat(local.manager_kms_services, ["acm.${local.region}.amazonaws.com", "secretsmanager.${local.region}.amazonaws.com"]) } }
      },
      {
        # Through Secrets Manager, only for writing the license key: no other
        # secret's value is encrypted or decrypted on adx-manager's behalf.
        Sid      = "KeyThroughSecretsManagerForLicenseOnly"
        Effect   = "Deny"
        Action   = ["kms:Decrypt", "kms:Encrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:CreateGrant"]
        Resource = "*"
        Condition = {
          StringEquals    = { "kms:ViaService" = "secretsmanager.${local.region}.amazonaws.com" }
          StringNotEquals = { "kms:EncryptionContext:SecretARN" = aws_secretsmanager_secret.this["ADX_LICENSE_KEY"].arn }
        }
      },
      {
        # A shell in a running container or an instance, and launching
        # instances: ADX runs on Fargate, or on your cluster's nodes.
        Sid    = "NoShells"
        Effect = "Deny"
        Action = [
          "ecs:ExecuteCommand",
          "ssm:StartSession",
          "ssm:SendCommand",
          "ssmmessages:*",
          "ec2-instance-connect:*",
          "ec2:RunInstances",
          "ec2:StartInstances",
          "ec2:CreateFleet",
          "ec2:RequestSpot*",
          "ec2:GetPasswordData",
          "ec2:GetConsoleOutput",
          "ec2:GetConsoleScreenshot",
        ]
        Resource = "*"
      },
      {
        # Connecting the VPC to anything outside it but the internet through
        # NAT, copying its traffic, and copying disks.
        Sid    = "NoNetworkLinks"
        Effect = "Deny"
        Action = [
          "ec2:*VpcPeeringConnection*",
          "ec2:*TransitGateway*",
          "ec2:*VpnConnection*",
          "ec2:*VpnGateway*",
          "ec2:*CustomerGateway*",
          "ec2:*ClientVpn*",
          "ec2:*TrafficMirror*",
          "ec2:*NetworkInterfacePermission*",
          "ec2:CreateSnapshot*",
          "ec2:ModifySnapshotAttribute",
          "ec2:CreateImage",
          "ec2:ModifyImageAttribute",
          "ec2:CreateInstanceExportTask",
          "ram:*",
        ]
        Resource = "*"
      },
      {
        # EKS: granting anyone, adx-manager included, access to a cluster or
        # an identity in it, and changing a cluster, its nodes or add-ons.
        # The access entry and Pod Identity associations are the bootstrap's
        # (eks.tf). Holds on ECS too, where no cluster is ADX's.
        Sid    = "NoClusterAccess"
        Effect = "Deny"
        Action = [
          "eks:CreateAccessEntry",
          "eks:UpdateAccessEntry",
          "eks:DeleteAccessEntry",
          "eks:AssociateAccessPolicy",
          "eks:DisassociateAccessPolicy",
          "eks:*PodIdentityAssociation*",
          "eks:AssociateIdentityProviderConfig",
          "eks:AssociateEncryptionConfig",
          "eks:UpdateClusterConfig",
          "eks:UpdateClusterVersion",
          "eks:CreateCluster",
          "eks:DeleteCluster",
          "eks:*Nodegroup*",
          "eks:*Addon*",
          "eks:*FargateProfile*",
          "eks:*Capability*",
        ]
        Resource = "*"
      },
      {
        # The record of what Dosu does, and the account itself.
        Sid    = "NoAuditOrAccountChanges"
        Effect = "Deny"
        Action = [
          "cloudtrail:StopLogging",
          "cloudtrail:DeleteTrail",
          "cloudtrail:UpdateTrail",
          "cloudtrail:PutEventSelectors",
          "cloudtrail:DeleteEventDataStore",
          "cloudtrail:StopEventDataStoreIngestion",
          "cloudtrail:UpdateEventDataStore",
          "config:Delete*",
          "config:Stop*",
          "guardduty:Delete*",
          "guardduty:Disable*",
          "guardduty:Update*",
          "organizations:*",
          "account:*",
          "acm:ExportCertificate",
          "lambda:AddPermission",
          "lambda:*FunctionUrl*",
          "wafv2:PutPermissionPolicy",
        ]
        Resource = "*"
      },
      {
        # Nothing outside ADX's region, except the global services: IAM and
        # STS (reading roles, its own identity) and Route 53.
        Sid       = "OnlyAdxRegion"
        Effect    = "Deny"
        NotAction = ["iam:*", "sts:*", "route53:*", "support:*", "health:*"]
        Resource  = "*"
        Condition = { StringNotEquals = { "aws:RequestedRegion" = local.region } }
      },
    ]
  }

  # Services adx-manager may never hold whole: an "s3:*" in permissions.tf
  # would reach the session bucket's objects through any action the denies
  # above miss.
  closed_services = [
    "iam", "sts", "kms", "secretsmanager", "s3", "logs", "lambda", "ssm", "ssmmessages",
    "ec2", "rds-db", "rds-data", "organizations", "account", "cloudtrail", "ram", "eks",
  ]

  allow_actions = distinct(flatten([for statements in values(local.manager_policies) : [for s in statements : s.Action]]))

  # What the guardrails deny: not the statements with a condition, such as a
  # key used other than through a service, which an allow may rightly grant
  # under another. A deny on every resource but some (NotResource) counts:
  # an allow of its action must name only those resources.
  deny_actions = distinct(flatten([
    for statements in values(local.guardrail_policies) : [for s in statements : try(s.Action, []) if try(s.Condition, null) == null]
  ]))
  deny_exempt = merge(flatten([
    for statements in values(local.guardrail_policies) : [
      for s in statements : { for a in s.Action : a => s.NotResource } if try(s.Condition, null) == null && try(s.NotResource, null) != null
    ]
  ])...)

  broad_in_allow = sort([for a in local.allow_actions : a if a == "*" || contains([for s in local.closed_services : "${s}:*"], a)])
  denied_in_allow = sort(distinct(flatten([
    for statements in values(local.manager_policies) : [
      for s in statements : [
        for a in s.Action : a if contains(local.deny_actions, a) && (
          !contains(keys(local.deny_exempt), a) || length(setsubtract(flatten([s.Resource]), lookup(local.deny_exempt, a, []))) > 0
        )
      ]
    ]
  ])))
}
