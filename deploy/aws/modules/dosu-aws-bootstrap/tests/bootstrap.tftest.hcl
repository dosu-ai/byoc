# Runs the bootstrap against a mocked provider: no AWS account or
# credentials, and nothing is created. Runs apply rather than plan because
# Terraform leaves mocked computed values unknown during a plan.
#   tofu test        (or terraform test)

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }
  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }
  mock_data "aws_region" {
    defaults = {
      region = "us-west-2"
    }
  }
  # A cluster with access entries on, whose OIDC issuer is the provider the
  # eks tests name.
  mock_data "aws_eks_cluster" {
    defaults = {
      access_config = [{ authentication_mode = "API_AND_CONFIG_MAP", bootstrap_cluster_creator_admin_permissions = false }]
      identity      = [{ oidc = [{ issuer = "https://oidc.eks.us-west-2.amazonaws.com/id/ABCDEF" }] }]
    }
  }
  # The provider checks ARNs it is given, so mocked ones must look real.
  mock_resource "aws_iam_policy" {
    defaults = {
      arn = "arn:aws:iam::123456789012:policy/adx-mock"
    }
  }
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/adx-mock"
    }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = {
      arn = "arn:aws:secretsmanager:us-west-2:123456789012:secret:adx-mock-AbCdEf"
    }
  }
  mock_resource "aws_kms_key" {
    defaults = {
      arn = "arn:aws:kms:us-west-2:123456789012:key/00000000-0000-0000-0000-000000000000"
    }
  }
}

variables {
  # Installations made before the rename to Dosu: the names below are adx-*.
  name          = "adx"
  region        = "us-west-2"
  dosu_role_arn = "arn:aws:iam::999999999999:role/adx-control"
  external_id   = "adx-acme-0123456789abcdef"
}

run "manager_withholds_data_access" {
  command = apply

  assert {
    condition     = length(local.broad_in_allow) == 0 && length(local.denied_in_allow) == 0
    error_message = "adx-manager's allows hold a whole closed service or an action its guardrails deny."
  }

  # The promised exclusions, checked by name as well as through the
  # guardrail lists, so loosening guardrails.tf's lists alone can't pass.
  assert {
    condition = length(setsubtract([
      "s3:GetObject*",
      "s3:PutBucketPolicy",
      "s3:PutAccountPublicAccessBlock",
      "secretsmanager:GetSecretValue",
      "secretsmanager:PutSecretValue",
      "secretsmanager:CreateSecret",
      "secretsmanager:UpdateSecret",
      "rds-db:connect",
      "rds:StartExportTask",
      "rds:ModifyDBSnapshotAttribute",
      "elasticfilesystem:ClientMount",
      "logs:GetLogEvents",
      "logs:StartQuery",
      "logs:PutSubscriptionFilter",
      "iam:CreateRole",
      "iam:Put*",
      "iam:Attach*",
      "iam:Update*",
      "iam:CreateAccessKey",
      "sts:AssumeRole",
      "kms:PutKeyPolicy",
      "kms:ScheduleKeyDeletion",
      "ecs:ExecuteCommand",
      "ssm:StartSession",
      "ec2:RunInstances",
      "cloudtrail:StopLogging",
      "organizations:*",
    ], local.deny_actions)) == 0
    error_message = "adx-manager's guardrails miss an action the bootstrap promises to deny."
  }

  # The S3 object deny covers every bucket but the state bucket's objects.
  assert {
    condition = one([
      for s in jsondecode(aws_iam_policy.manager_guardrails["data"].policy).Statement : s.NotResource if s.Sid == "NoObjects"
    ]) == ["arn:aws:s3:::adx-tofu-state-123456789012-us-west-2/*"]
    error_message = "The object deny must exempt the state bucket's objects only."
  }

  # Direct use of a key is denied whatever the allows say.
  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.manager_guardrails["control"].policy).Statement : s if s.Sid == "NoDirectKeyUse"]) == 1
    error_message = "adx-manager must be denied using a key outside S3, RDS and EFS."
  }

  assert {
    condition = one([
      for s in jsondecode(aws_iam_policy.manager_guardrails["control"].policy).Statement :
      s.Condition.StringNotEquals["kms:EncryptionContext:SecretARN"] if s.Sid == "KeyThroughSecretsManagerForLicenseOnly"
    ]) == aws_secretsmanager_secret.this["ADX_LICENSE_KEY"].arn
    error_message = "Through Secrets Manager, adx-manager must use the key for the license key alone."
  }

  assert {
    condition = one([
      for s in jsondecode(aws_iam_policy.manager_guardrails["control"].policy).Statement : s.Condition if s.Sid == "OnlyAdxRegion"
    ]) == { StringNotEquals = { "aws:RequestedRegion" = "us-west-2" } }
    error_message = "adx-manager must be denied every region but the installation's."
  }

  # Spot checks that what Dosu needs is there.
  assert {
    condition = length(setsubtract([
      "ec2:Create*",
      "elasticloadbalancing:*",
      "ecs:*",
      "rds:*",
      "s3:CreateBucket",
      "secretsmanager:DescribeSecret",
      "logs:CreateLogGroup",
      "cloudwatch:*Alarm*",
      "lambda:CreateFunction",
      "lambda:InvokeFunction",
      "iam:PassRole",
    ], local.allow_actions)) == 0
    error_message = "adx-manager is missing an action Dosu needs."
  }

  # Secrets: metadata, and writing the license key's value, nothing else.
  assert {
    condition     = length([for a in local.allow_actions : a if startswith(a, "secretsmanager:") && !contains(["secretsmanager:DescribeSecret", "secretsmanager:ListSecretVersionIds", "secretsmanager:GetResourcePolicy", "secretsmanager:ListSecrets", "secretsmanager:PutSecretValue"], a)]) == 0
    error_message = "adx-manager may only read secrets' metadata, and write the license key."
  }
  assert {
    condition = alltrue([
      for s in flatten(values(local.manager_policies)) : s.Resource == aws_secretsmanager_secret.this["ADX_LICENSE_KEY"].arn
      if contains(s.Action, "secretsmanager:PutSecretValue")
    ])
    error_message = "adx-manager may write the license key's value only."
  }
  assert {
    condition = one([
      for s in jsondecode(aws_iam_policy.manager_guardrails["data"].policy).Statement : s.NotResource if s.Sid == "NoSecretWrites"
    ]) == [aws_secretsmanager_secret.this["ADX_LICENSE_KEY"].arn]
    error_message = "The secret write deny must exempt the license key only."
  }

  # Without a key of the installation's, its only KMS permission is ACM's grant.
  assert {
    condition     = [for s in jsondecode(aws_iam_policy.manager["access"].policy).Statement : s.Sid if anytrue([for a in s.Action : startswith(a, "kms:")])] == ["AcmKeyGrants"]
    error_message = "Without a key, adx-manager may only let ACM make a grant."
  }

  assert {
    condition = one([for s in jsondecode(aws_iam_policy.manager["access"].policy).Statement : s.Condition if s.Sid == "AcmKeyGrants"]) == {
      StringEquals = { "kms:ViaService" = "acm.us-west-2.amazonaws.com" }
      Bool         = { "kms:GrantIsForAWSResource" = "true" }
    }
    error_message = "ACM's grant must be through ACM and for an AWS resource."
  }

  # IAM's quota is ten managed policies per role.
  assert {
    condition     = length(aws_iam_role_policy_attachment.manager) <= 10
    error_message = "adx-manager has more managed policies than IAM allows by default."
  }
}

run "dosu_assumes_with_external_id" {
  command = apply

  assert {
    condition = jsondecode(aws_iam_role.manager.assume_role_policy).Statement == [
      {
        Sid       = "Dosu"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::999999999999:role/adx-control" }
        Action    = "sts:AssumeRole"
        Condition = { StringEquals = { "sts:ExternalId" = "adx-acme-0123456789abcdef" } }
      },
      {
        Sid       = "DosuSourceIdentity"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::999999999999:role/adx-control" }
        Action    = "sts:SetSourceIdentity"
      },
    ]
    error_message = "Only Dosu's role, with the external ID, may assume adx-manager."
  }

  assert {
    condition     = aws_iam_role.manager.max_session_duration == 3600
    error_message = "Dosu's sessions must last an hour at most."
  }

  # adx-manager may pass the 14 runtime roles (7 task + 7 execution, excluding
  # adx-seshi-sql) to ECS and the runner to Lambda, nothing else.
  assert {
    condition = toset([
      for s in jsondecode(aws_iam_policy.manager["access"].policy).Statement : s.Condition.StringEquals["iam:PassedToService"] if contains(s.Action, "iam:PassRole")
      ]) == toset(["ecs-tasks.amazonaws.com", "lambda.amazonaws.com"]) && length(one([
        for s in jsondecode(aws_iam_policy.manager["access"].policy).Statement : s.Resource if s.Sid == "PassRuntimeRoles"
    ])) == 14
    error_message = "adx-manager may pass exactly the 14 workload roles to ECS tasks (excluding seshi_sql) and the runner to Lambda."
  }

  assert {
    condition = contains(one([
      for s in jsondecode(aws_iam_policy.manager["storage"].policy).Statement : s.Resource if s.Sid == "Buckets"
    ]), "arn:aws:s3:::adx-search-123456789012-us-west-2") && contains(output.generated_secrets, "ADX_SESHI_SQL_TOKEN")
    error_message = "adx-manager must manage the search bucket and ADX_SESHI_SQL_TOKEN must be in generated_secrets."
  }
}

run "revoke_dosu_access" {
  command = apply

  variables {
    dosu_access = false
  }

  assert {
    condition     = alltrue([for st in jsondecode(aws_iam_role.manager.assume_role_policy).Statement : st.Effect == "Deny"])
    error_message = "With dosu_access = false, Dosu's role must be denied."
  }

  assert {
    condition     = length(aws_iam_policy.manager) == 6
    error_message = "Revoking Dosu's access must leave adx-manager's policies in place."
  }
}

# Changing a managed policy's description replaces it, which fails for a
# named policy, so an install named adx keeps the old ones.
run "adx_keeps_policy_descriptions" {
  command = plan

  assert {
    condition = (
      aws_iam_policy.manager["access"].description == "What Dosu may do to run ADX: access. Created by adx-aws-bootstrap; see permissions.tf there." &&
      aws_iam_policy.manager_guardrails["control"].description == "What Dosu must never do in this account: control. Created by adx-aws-bootstrap; see guardrails.tf there."
    )
    error_message = "An install named adx keeps its managed policies' descriptions."
  }
}

run "clock" {
  command = apply

  module {
    source = "./tests/clock"
  }
}

run "support_window_closed_by_default" {
  command = apply

  assert {
    condition     = length(aws_iam_policy.manager_support_window) == 0 && output.support_window == null
    error_message = "With no support_window_expires, adx-manager must get no log access."
  }
  assert {
    condition = length([
      for st in jsondecode(aws_iam_policy.manager_guardrails["data"].policy).Statement : st
      if st.Sid == "NoLogReads" && try(st.Resource, null) == "*" && try(st.Condition, null) == null && length(st.Action) == 5
    ]) == 1
    error_message = "With the window closed, NoLogReads must deny every read, everywhere, at all times."
  }
}

run "support_window_open_on_ecs" {
  command = apply

  variables {
    support_window_expires = run.clock.in_72h
  }

  assert {
    condition     = length(aws_iam_role_policy_attachment.manager_support_window) == 1
    error_message = "An open support window must attach its policy to adx-manager."
  }
  assert {
    condition     = aws_iam_policy.manager_support_window[0].description == "Dosu may read ADX's logs until ${var.support_window_expires}. Opened by you in adx-aws-bootstrap (support_window_expires)."
    error_message = "An install named adx keeps the support window policy's description, which a change would replace."
  }
  assert {
    condition = jsondecode(aws_iam_policy.manager_support_window[0].policy).Statement[0].Resource == [
      "arn:aws:logs:us-west-2:123456789012:log-group:/adx/*",
      "arn:aws:logs:us-west-2:123456789012:log-group:/adx/*:*",
      "arn:aws:logs:us-west-2:123456789012:log-group:/aws/lambda/adx-*",
      "arn:aws:logs:us-west-2:123456789012:log-group:/aws/lambda/adx-*:*",
    ]
    error_message = "On ECS the window must cover the installation's log groups only."
  }
  assert {
    condition = alltrue([
      for st in jsondecode(aws_iam_policy.manager_support_window[0].policy).Statement :
      st.Condition.DateLessThan["aws:CurrentTime"] == var.support_window_expires
    ])
    error_message = "Every statement of the window must end at support_window_expires."
  }
  assert {
    condition = length(setintersection(
      flatten([for st in jsondecode(aws_iam_policy.manager_support_window[0].policy).Statement : st.Action]),
      ["logs:DescribeQueries", "logs:StartLiveTail", "logs:CreateExportTask", "logs:Unmask"],
    )) == 0
    error_message = "The window must not list others' queries, tail, export or unmask logs."
  }
  assert {
    condition = length([
      for st in jsondecode(aws_iam_policy.manager_guardrails["data"].policy).Statement : st
      if st.Sid == "NoLogReads" && try(st.Condition, null) == null && try(st.NotResource, null) == jsondecode(aws_iam_policy.manager_support_window[0].policy).Statement[0].Resource
    ]) == 1
    error_message = "While the window is open, reads outside its groups must stay denied, unconditionally."
  }
  assert {
    condition = length([
      for st in jsondecode(aws_iam_policy.manager_guardrails["data"].policy).Statement : st
      if st.Sid == "NoLogReadsAfterWindow" && try(st.Resource, null) == "*" && try(st.Condition.DateGreaterThan["aws:CurrentTime"], null) == var.support_window_expires
    ]) == 1
    error_message = "While the window is open, every read must be denied from its end on."
  }
  assert {
    condition = alltrue([
      for st in jsondecode(aws_iam_policy.manager_guardrails["data"].policy).Statement :
      try(st.Condition, null) == null && contains(st.Action, "logs:CreateExportTask") && contains(st.Action, "logs:Unmask") && contains(st.Action, "logs:StartLiveTail") if st.Sid == "NoLogContents"
    ])
    error_message = "Exporting, tailing, streaming and unmasking logs must stay denied while the window is open."
  }
}

run "support_window_on_eks_needs_groups" {
  command = plan

  variables {
    runtime                = "eks"
    eks                    = { cluster_name = "prod" }
    support_window_expires = run.clock.in_24h
  }

  expect_failures = [aws_iam_policy.manager_support_window]
}

run "support_window_on_eks" {
  command = apply

  variables {
    runtime                   = "eks"
    eks                       = { cluster_name = "prod" }
    support_window_expires    = run.clock.in_24h
    support_window_log_groups = ["/eks/prod/adx"]
  }

  assert {
    condition = jsondecode(aws_iam_policy.manager_support_window[0].policy).Statement[0].Resource == [
      "arn:aws:logs:us-west-2:123456789012:log-group:/eks/prod/adx",
      "arn:aws:logs:us-west-2:123456789012:log-group:/eks/prod/adx:*",
    ]
    error_message = "On EKS the window must cover the groups named in support_window_log_groups."
  }
}

run "support_window_past_is_closed" {
  command = apply

  variables {
    support_window_expires = "2020-01-01T00:00:00Z"
  }

  assert {
    condition     = length(aws_iam_policy.manager_support_window) == 0 && output.support_window == null
    error_message = "A support window whose time has passed must grant nothing."
  }
}

run "support_window_needs_dosu_access" {
  command = apply

  variables {
    dosu_access            = false
    support_window_expires = run.clock.in_24h
  }

  assert {
    condition     = length(aws_iam_policy.manager_support_window) == 0
    error_message = "With dosu_access = false, the support window must grant nothing."
  }
}

run "support_window_at_most_a_week" {
  command = plan

  variables {
    support_window_expires = run.clock.in_200h
  }

  expect_failures = [aws_iam_policy.manager_support_window]
}

run "support_window_rejects_bad_inputs" {
  command = plan

  variables {
    support_window_expires    = "next friday"
    support_window_log_groups = []
  }

  expect_failures = [var.support_window_expires, var.support_window_log_groups]
}

run "runtime_roles_are_scoped" {
  command = apply

  assert {
    condition     = length(aws_iam_role.task) == 7 && length(aws_iam_role.execution) == 7
    error_message = "Expected a task and an execution role for each of the seven workloads."
  }

  assert {
    condition     = aws_iam_role.task["seshi_worker"].name == "adx-seshi-worker" && aws_iam_role.execution["seshi_worker"].name == "adx-seshi-worker-execution" && aws_iam_role.seshi_sql.name == "adx-seshi-sql"
    error_message = "Expected hyphenated role names for seshi-worker and seshi-sql."
  }

  assert {
    condition     = output.search_bucket == "adx-search-123456789012-us-west-2" && output.seshi_sql_role_arn == aws_iam_role.seshi_sql.arn
    error_message = "Expected default search bucket name and seshi_sql_role_arn output."
  }

  # The dashboard's tasks start with its one secret.
  assert {
    condition = one([
      for s in jsondecode(aws_iam_role_policy.execution["dashboard"].policy).Statement : s.Resource if s.Sid == "InjectSecrets"
    ]) == [aws_secretsmanager_secret.this["SUPABASE_PUBLISHABLE_KEY"].arn]
    error_message = "The dashboard's execution role must read only SUPABASE_PUBLISHABLE_KEY."
  }

  # The API's code calls no AWS API: no task policy at all.
  assert {
    condition     = !contains(keys(aws_iam_role_policy.task), "api") && !contains(keys(aws_iam_role_policy.task), "dashboard")
    error_message = "The API and dashboard task roles must hold nothing."
  }

  # seshi: session bucket RW, search bucket RO, adx-seshi- secrets, and
  # sts:AssumeRole on adx-seshi-sql only.
  assert {
    condition = toset(flatten([
      for s in jsondecode(aws_iam_role_policy.task["seshi"].policy).Statement : s.Resource
      ])) == toset([
      "arn:aws:secretsmanager:us-west-2:123456789012:secret:adx-seshi-*",
      "arn:aws:s3:::adx-sessions-123456789012-us-west-2",
      "arn:aws:s3:::adx-sessions-123456789012-us-west-2/*",
      "arn:aws:s3:::adx-search-123456789012-us-west-2",
      "arn:aws:s3:::adx-search-123456789012-us-west-2/*",
      aws_iam_role.seshi_sql.arn,
    ])
    error_message = "seshi's task role must reach session_bucket, search_bucket, adx-seshi-* secrets, and adx-seshi-sql only."
  }
  assert {
    condition = one([
      for s in jsondecode(aws_iam_role_policy.task["seshi"].policy).Statement : s.Action if s.Sid == "SearchObjects"
    ]) == ["s3:GetObject"]
    error_message = "seshi API has read-only object access to search_bucket."
  }

  # seshi_worker: session bucket RW and search bucket RW only (no secrets API, no STS).
  assert {
    condition = toset(flatten([
      for s in jsondecode(aws_iam_role_policy.task["seshi_worker"].policy).Statement : s.Resource
      ])) == toset([
      "arn:aws:s3:::adx-sessions-123456789012-us-west-2",
      "arn:aws:s3:::adx-sessions-123456789012-us-west-2/*",
      "arn:aws:s3:::adx-search-123456789012-us-west-2",
      "arn:aws:s3:::adx-search-123456789012-us-west-2/*",
    ])
    error_message = "seshi_worker must reach session_bucket and search_bucket only."
  }

  # seshi_sql: trusted only by adx-seshi, read-only on search_bucket only.
  assert {
    condition = jsondecode(aws_iam_role.seshi_sql.assume_role_policy).Statement == [{
      Sid       = "SeshiApi"
      Effect    = "Allow"
      Principal = { AWS = aws_iam_role.task["seshi"].arn }
      Action    = ["sts:AssumeRole"]
      Condition = { StringEquals = { "aws:PrincipalAccount" = "123456789012" } }
    }]
    error_message = "adx-seshi-sql must trust adx-seshi in this account only."
  }
  assert {
    condition = toset(flatten([
      for s in jsondecode(aws_iam_role_policy.seshi_sql.policy).Statement : s.Resource
      ])) == toset([
      "arn:aws:s3:::adx-search-123456789012-us-west-2",
      "arn:aws:s3:::adx-search-123456789012-us-west-2/*",
    ]) && one([for s in jsondecode(aws_iam_role_policy.seshi_sql.policy).Statement : s.Action if s.Sid == "SearchObjects"]) == ["s3:GetObject"]
    error_message = "adx-seshi-sql must hold read-only access to search_bucket only."
  }
  assert {
    condition = alltrue([
      for p in [
        aws_iam_role_policy.task["seshi"].policy,
        aws_iam_role_policy.task["seshi_worker"].policy,
        aws_iam_role_policy.seshi_sql.policy,
        ] : alltrue([
          for s in jsondecode(p).Statement : try(s.Condition.Bool["aws:SecureTransport"] == "true", false)
          if contains(["SessionBucket", "SessionObjects", "SearchBucket", "SearchObjects"], s.Sid)
      ])
    ])
    error_message = "All workload S3 access to session_bucket and search_bucket must require aws:SecureTransport = true."
  }

  # The first-run job may set the installation's database's password, on that instance.
  assert {
    condition = one([
      for s in jsondecode(aws_iam_role_policy.task["migrate"].policy).Statement : s.Resource if s.Sid == "DatabaseInit"
    ]) == "arn:aws:rds:us-west-2:123456789012:db:adx-postgres"
    error_message = "The migrate role's database access must be the installation's instance only."
  }

  # Only ECS in this account assumes the runtime roles.
  assert {
    condition     = jsondecode(aws_iam_role.task["worker"].assume_role_policy).Statement[0].Condition.StringEquals["aws:SourceAccount"] == "123456789012"
    error_message = "The runtime roles must trust ECS for this account only."
  }

  # The job runner runs the installation's job task definitions in the installation's cluster.
  assert {
    condition = one([
      for s in jsondecode(aws_iam_role_policy.job_runner[0].policy).Statement : s.Resource if s.Sid == "RunJobs"
    ]) == "arn:aws:ecs:us-west-2:123456789012:task-definition/adx-*-job:*"
    error_message = "The job runner may run the installation's jobs only."
  }
}

run "secrets_are_created_empty" {
  command = apply

  variables {
    extra_secrets = { GITHUB_TOKEN = "Token for GitHub." }
  }

  assert {
    condition     = length(aws_secretsmanager_secret.this) == 20
    error_message = "Expected the installation's 19 secrets and the extra one."
  }

  assert {
    condition     = aws_secretsmanager_secret.this["ADX_SESHI_ADMIN_TOKEN"].name == "adx-seshi-admin-token" && aws_secretsmanager_secret.this["ADX_SESHI_SQL_TOKEN"].name == "adx-seshi-sql-token"
    error_message = "Secrets must be named as on GCP."
  }

  assert {
    condition = output.provided_secrets == {
      OPENAI_API_KEY           = "adx-openai-api-key"
      ANTHROPIC_API_KEY        = "adx-anthropic-api-key"
      OPENAI_EMBEDDING_API_KEY = "adx-openai-embedding-api-key"
      GOOGLE_CLIENT_SECRET     = "adx-google-client-secret"
      OIDC_CLIENT_SECRET       = "adx-oidc-client-secret"
      GITHUB_TOKEN             = "adx-github-token"
    }
    error_message = "The provided secrets are the LLM keys and the extra ones; Dosu writes the license key."
  }

  assert {
    condition     = contains(output.generated_secrets, "POSTGRES_PASSWORD") && !contains(output.generated_secrets, "OPENAI_API_KEY") && !contains(output.generated_secrets, "GOOGLE_CLIENT_SECRET")
    error_message = "The first-run job generates the installation's own secrets, not the LLM keys."
  }
  assert {
    condition     = aws_secretsmanager_secret.this["ADX_INSTALLATION_ID"].name == "adx-installation-id" && contains(output.generated_secrets, "ADX_INSTALLATION_ID")
    error_message = "The first-run job generates the installation's ID."
  }
}

run "state_bucket" {
  command = apply

  assert {
    condition     = aws_s3_bucket.state.bucket == "adx-tofu-state-123456789012-us-west-2"
    error_message = "The state bucket's default name is adx-tofu-state-ACCOUNT-REGION."
  }

  assert {
    condition     = aws_s3_bucket_versioning.state.versioning_configuration[0].status == "Enabled"
    error_message = "The state bucket must be versioned."
  }

  assert {
    condition     = one(aws_s3_bucket_server_side_encryption_configuration.state.rule).apply_server_side_encryption_by_default[0].sse_algorithm == "AES256"
    error_message = "Without a key, the state bucket uses S3 managed encryption."
  }

  assert {
    condition     = length(aws_s3_account_public_access_block.this) == 1
    error_message = "The account blocks public S3 access by default."
  }

  # adx-manager reads and writes objects of this bucket only.
  assert {
    condition = one([
      for s in jsondecode(aws_iam_policy.manager["storage"].policy).Statement : s.Resource if s.Sid == "State"
    ]) == "arn:aws:s3:::adx-tofu-state-123456789012-us-west-2/*"
    error_message = "adx-manager's object access must be the state bucket's."
  }
}

run "cmek_created" {
  command = apply

  variables {
    create_kms_key = true
  }

  assert {
    condition     = length(aws_kms_key.this) == 1 && aws_kms_key.this[0].enable_key_rotation
    error_message = "create_kms_key makes a rotated key."
  }

  assert {
    condition     = aws_secretsmanager_secret.this["JWT_SECRET"].kms_key_id == aws_kms_key.this[0].arn
    error_message = "The secrets must be encrypted with the key."
  }

  assert {
    condition = one([
      for s in jsondecode(aws_iam_policy.manager["access"].policy).Statement : s.Condition.StringEquals["kms:ViaService"] if s.Sid == "UseKeyThroughServices"
      ]) == [
      "s3.us-west-2.amazonaws.com",
      "rds.us-west-2.amazonaws.com",
      "elasticfilesystem.us-west-2.amazonaws.com",
    ]
    error_message = "adx-manager may use the key through S3, RDS and EFS only."
  }

  assert {
    condition     = output.kms_key_arn == aws_kms_key.this[0].arn
    error_message = "The output must pass the key on to the base module."
  }
}

run "cmek_yours" {
  command = apply

  variables {
    kms_key_arn = "arn:aws:kms:us-west-2:123456789012:key/0f0e0d0c-0b0a-0908-0706-050403020100"
  }

  assert {
    condition     = length(aws_kms_key.this) == 0
    error_message = "With your key, the bootstrap makes none."
  }

  assert {
    condition     = one(aws_s3_bucket_server_side_encryption_configuration.state.rule).apply_server_side_encryption_by_default[0].kms_master_key_id == var.kms_key_arn
    error_message = "The state bucket must be encrypted with your key."
  }

  assert {
    condition     = length([for s in jsondecode(aws_iam_role_policy.task["seshi"].policy).Statement : s if s.Sid == "SessionKey"]) == 1 && length([for s in jsondecode(aws_iam_role_policy.task["seshi_worker"].policy).Statement : s if s.Sid == "SessionKey"]) == 1 && one([for s in jsondecode(aws_iam_role_policy.seshi_sql.policy).Statement : s.Action if s.Sid == "SearchKey"]) == ["kms:Decrypt"]
    error_message = "seshi and seshi_worker use the key through S3 and seshi_sql gets kms:Decrypt only through S3."
  }
}

run "rejects_two_keys" {
  command = plan

  variables {
    create_kms_key = true
    kms_key_arn    = "arn:aws:kms:us-west-2:123456789012:key/0f0e0d0c-0b0a-0908-0706-050403020100"
  }

  expect_failures = [aws_kms_key.this]
}

run "rejects_another_region" {
  command = plan

  variables {
    region = "eu-west-1"
  }

  expect_failures = [aws_iam_role.manager]
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    dosu_role_arn = "adx-control"
    external_id   = "short"
  }

  expect_failures = [
    var.dosu_role_arn,
    var.external_id,
  ]
}

# --- runtime = "eks" -----------------------------------------------------------

run "eks_roles_are_pod_identity_only" {
  command = apply

  variables {
    runtime = "eks"
    eks = {
      cluster_name      = "prod"
      oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.us-west-2.amazonaws.com/id/ABCDEF"
    }
  }

  # Only the workloads that call AWS get a role, and nothing ECS needs exists.
  assert {
    condition     = toset(keys(aws_iam_role.task)) == toset(["seshi", "seshi_worker", "migrate"])
    error_message = "On EKS only seshi, seshi_worker and migrate get a role."
  }
  assert {
    condition     = length(aws_iam_role.execution) == 0 && length(aws_iam_role.job_runner) == 0
    error_message = "On EKS there are no execution roles and no job runner."
  }

  # Each role is for its own ServiceAccount, namespace and cluster.
  assert {
    condition = alltrue([for name, sa in { seshi = "adx-seshi", seshi_worker = "adx-seshi-worker", migrate = "adx-migrate" } : (
      jsondecode(aws_iam_role.task[name].assume_role_policy).Statement[0].Principal.Service == "pods.eks.amazonaws.com" &&
      jsondecode(aws_iam_role.task[name].assume_role_policy).Statement[0].Condition.StringEquals["aws:RequestTag/kubernetes-service-account"] == sa &&
      jsondecode(aws_iam_role.task[name].assume_role_policy).Statement[0].Condition.StringEquals["aws:RequestTag/kubernetes-namespace"] == "adx" &&
      jsondecode(aws_iam_role.task[name].assume_role_policy).Statement[0].Condition.ArnEquals["aws:SourceArn"] == "arn:aws:eks:us-west-2:123456789012:cluster/prod"
    )])
    error_message = "A Pod Identity role isn't bound to its ServiceAccount, namespace and cluster."
  }
  assert {
    condition     = { for k, a in aws_eks_pod_identity_association.this : k => "${a.namespace}/${a.service_account}" } == { seshi = "adx/adx-seshi", seshi_worker = "adx/adx-seshi-worker", migrate = "adx/adx-migrate" }
    error_message = "The Pod Identity associations don't match the ServiceAccounts."
  }

  # adx-manager is in its group and has no AWS access policy on the cluster.
  assert {
    condition     = aws_eks_access_entry.manager[0].kubernetes_groups == toset(["adx:manager"]) && aws_eks_access_entry.manager[0].type == "STANDARD"
    error_message = "adx-manager's access entry must put it in adx:manager and nothing more."
  }

  # Its allows: no ECS, Lambda, EFS or VPC creation; DescribeCluster on the
  # one cluster.
  assert {
    condition     = length([for a in local.allow_actions : a if can(regex("^(ecs|lambda|elasticfilesystem|servicediscovery|application-autoscaling|wafv2):", a)) || contains(["ec2:Create*", "ec2:Delete*", "elasticloadbalancing:*"], a)]) == 0
    error_message = "adx-manager holds ECS, Lambda, EFS or VPC creation on EKS."
  }
  assert {
    condition     = one([for s in local.manager_policies.compute : s.Resource if s.Sid == "Cluster"]) == "arn:aws:eks:us-west-2:123456789012:cluster/prod"
    error_message = "adx-manager's eks:DescribeCluster must name the cluster."
  }
  # In a shared account: security groups, RDS and certificates only tagged
  # managed-by = adx, and no DNS without eks.domain.
  assert {
    condition = alltrue([for s in flatten(values(local.manager_policies)) : (
      try(s.Condition.StringEquals["aws:ResourceTag/managed-by"], null) == "adx" ||
      try(s.Condition.StringEquals["aws:RequestTag/managed-by"], null) == "adx" ||
      try(s.Condition.StringEquals["ec2:CreateAction"], null) == "CreateSecurityGroup" ||
      contains(["CreateSecurityGroupInVpc", "SecurityGroupRules"], s.Sid)
      ) if length([for a in flatten([s.Action]) : a if can(regex("^(ec2:(Create|Delete|Authorize|Revoke|Modify)|rds:(\\*|Create|Delete|Modify)|acm:(Delete|Request|Add|Remove))", a))]) > 0
    ])
    error_message = "On EKS adx-manager may change only security groups, RDS resources and certificates tagged managed-by = adx."
  }
  assert {
    condition     = length([for a in local.allow_actions : a if startswith(a, "route53:Change") && a != "route53:ChangeTagsForResource"]) == 0
    error_message = "Without eks.domain adx-manager may change no DNS records."
  }
  assert {
    condition     = length(local.broad_in_allow) == 0 && length(local.denied_in_allow) == 0
    error_message = "adx-manager's allows hold a whole closed service or an action its guardrails deny."
  }
  assert {
    condition     = length(setsubtract(["eks:CreateAccessEntry", "eks:AssociateAccessPolicy", "eks:*PodIdentityAssociation*", "eks:UpdateClusterConfig", "eks:*Addon*"], local.deny_actions)) == 0
    error_message = "The guardrails must deny the EKS APIs that grant cluster access."
  }

  # adx-secrets: through IRSA, for adx-secrets in adx only, reading only.
  assert {
    condition = (
      jsondecode(aws_iam_role.secrets[0].assume_role_policy).Statement[0].Principal.Federated == "arn:aws:iam::123456789012:oidc-provider/oidc.eks.us-west-2.amazonaws.com/id/ABCDEF" &&
      jsondecode(aws_iam_role.secrets[0].assume_role_policy).Statement[0].Condition.StringEquals["oidc.eks.us-west-2.amazonaws.com/id/ABCDEF:sub"] == "system:serviceaccount:adx:adx-secrets"
    )
    error_message = "adx-secrets must be assumable by the ServiceAccount adx-secrets in adx only."
  }
  assert {
    condition     = jsondecode(aws_iam_role_policy.secrets[0].policy).Statement[0].Action == ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    error_message = "adx-secrets must only read secrets."
  }
  # Pod Identity tags are transitive: seshi's hop to adx-seshi-sql needs TagSession on both sides.
  assert {
    condition = (
      jsondecode(aws_iam_role.seshi_sql.assume_role_policy).Statement[0].Action == ["sts:AssumeRole", "sts:TagSession"] &&
      one([for s in jsondecode(aws_iam_role_policy.task["seshi"].policy).Statement : s.Action if s.Sid == "AssumeSeshiSql"]) == ["sts:AssumeRole", "sts:TagSession"]
    )
    error_message = "On EKS adx-seshi must be able to tag the adx-seshi-sql session, and adx-seshi-sql must allow it."
  }

  assert {
    condition     = output.eks.secret_store_provider.aws.auth.jwt.serviceAccountRef.name == "adx-secrets" && output.eks.service_account_annotations.secrets["eks.amazonaws.com/role-arn"] != null
    error_message = "The SecretStore must authenticate as adx-secrets through IRSA."
  }
}

run "eks_dns_only_for_the_domain" {
  command = apply

  variables {
    runtime = "eks"
    eks     = { cluster_name = "prod", domain = "adx.acme.example" }
  }

  assert {
    condition     = one([for s in local.manager_policies.network : s.Condition["ForAllValues:StringLike"]["route53:ChangeResourceRecordSetsNormalizedRecordNames"] if s.Sid == "DnsRecords"]) == ["adx.acme.example", "*.adx.acme.example"]
    error_message = "adx-manager may change DNS records only for eks.domain and the names under it."
  }

  # Every ARN names its account once, after the region: a doubled account ID
  # matches nothing, and the mocked provider wouldn't notice.
  assert {
    condition = alltrue([for r in flatten([for s in flatten(values(local.manager_policies)) : flatten([try(s.Resource, [])])]) :
      can(regex("^arn:aws:[a-z0-9-]+:[a-z0-9-]*:(123456789012|\\*)?:", r)) && !can(regex("^arn:aws:[a-z0-9-]+:[a-z0-9-]*:[0-9]{12}:[0-9]{12}:", r))
    if startswith(r, "arn:")])
    error_message = "An adx-manager policy has a malformed ARN (the account ID twice, or in the wrong place)."
  }
}

run "eks_secrets_through_the_controller" {
  command = apply

  variables {
    runtime = "eks"
    eks = {
      cluster_name                         = "prod"
      namespace                            = "adx-staging"
      external_secrets_controller_role_arn = "arn:aws:iam::123456789012:role/external-secrets"
    }
  }

  assert {
    condition     = jsondecode(aws_iam_role.secrets[0].assume_role_policy).Statement[0].Principal.AWS == "arn:aws:iam::123456789012:role/external-secrets"
    error_message = "adx-secrets must trust the controller's role."
  }
  assert {
    condition     = output.eks.secret_store_provider.aws.role != null && length(output.eks.service_account_annotations) == 0
    error_message = "The SecretStore must assume adx-secrets from the controller's identity."
  }
  assert {
    condition     = jsondecode(aws_iam_role.task["seshi"].assume_role_policy).Statement[0].Condition.StringEquals["aws:RequestTag/kubernetes-namespace"] == "adx-staging"
    error_message = "The roles must follow eks.namespace."
  }
}

run "eks_pull_mode" {
  command = apply

  variables {
    runtime = "eks"
    eks = {
      cluster_name = "prod"
      pull_mode    = true
    }
  }

  assert {
    condition     = length(aws_eks_access_entry.manager) == 0 && length(aws_iam_role.secrets) == 0 && output.eks.secret_store_provider == null
    error_message = "Pull mode with Kubernetes Secrets needs no access entry and no adx-secrets."
  }

  assert {
    condition     = !contains(local.allow_actions, "eks:DescribeCluster")
    error_message = "In pull mode adx-manager can't describe the cluster."
  }

  assert {
    condition     = !contains(keys(aws_iam_policy.manager), "compute")
    error_message = "With no statements left, adx-manager-compute isn't made: IAM refuses an empty policy."
  }
}

run "rejects_eks_without_a_cluster" {
  command = plan

  variables {
    runtime = "eks"
  }

  expect_failures = [aws_iam_role.manager]
}

run "rejects_two_secret_readers" {
  command = plan

  variables {
    runtime = "eks"
    eks = {
      cluster_name                         = "prod"
      oidc_provider_arn                    = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.us-west-2.amazonaws.com/id/ABCDEF"
      external_secrets_controller_role_arn = "arn:aws:iam::123456789012:role/external-secrets"
    }
  }

  expect_failures = [var.eks]
}

# The cluster's own settings stop the plan before anything is made.
run "refuses_a_cluster_without_access_entries" {
  command = plan

  variables {
    runtime = "eks"
    eks     = { cluster_name = "prod" }
  }

  override_data {
    target = data.aws_eks_cluster.this
    values = {
      access_config = [{ authentication_mode = "CONFIG_MAP", bootstrap_cluster_creator_admin_permissions = false }]
    }
  }

  expect_failures = [data.aws_eks_cluster.this[0]]
}

run "refuses_another_clusters_oidc_provider" {
  command = plan

  variables {
    runtime = "eks"
    eks = {
      cluster_name      = "prod"
      oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.us-west-2.amazonaws.com/id/SOMEONEELSE"
    }
  }

  expect_failures = [data.aws_eks_cluster.this[0]]
}

run "bedrock_access" {
  command = apply

  variables {
    bedrock_access = true
  }

  # The API and the worker call Bedrock's models, in any region, and nothing
  # else does.
  assert {
    condition = toset(flatten([
      for s in jsondecode(aws_iam_role_policy.task["api"].policy).Statement : s.Resource
      ])) == toset([
      "arn:aws:bedrock:*::foundation-model/anthropic.*",
      "arn:aws:bedrock:*::foundation-model/openai.*",
      "arn:aws:bedrock:*::foundation-model/cohere.embed-*",
      "arn:aws:bedrock:*::foundation-model/amazon.titan-embed-*",
      "arn:aws:bedrock:*:123456789012:inference-profile/*",
      "arn:aws:bedrock-mantle:*:123456789012:project/*",
    ])
    error_message = "With bedrock_access the API's task role reaches Bedrock's models only."
  }
  assert {
    condition     = contains(keys(aws_iam_role_policy.task), "worker") && !contains(keys(aws_iam_role_policy.task), "dashboard")
    error_message = "With bedrock_access the worker gets Bedrock too, and the dashboard nothing."
  }
  assert {
    condition     = alltrue([for name in ["seshi", "seshi_worker", "migrate"] : !strcontains(aws_iam_role_policy.task[name].policy, "bedrock")])
    error_message = "Only the API and the worker reach Bedrock."
  }
}

run "eks_bedrock_access" {
  command = apply

  variables {
    runtime        = "eks"
    bedrock_access = true
    eks = {
      cluster_name      = "prod"
      oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.us-west-2.amazonaws.com/id/ABCDEF"
    }
  }

  # On EKS the API and the worker get a Pod Identity role for Bedrock.
  assert {
    condition     = toset(keys(aws_iam_role.task)) == toset(["api", "worker", "seshi", "seshi_worker", "migrate"])
    error_message = "On EKS with bedrock_access the API and the worker get a role."
  }
}

# A new installation is named dosu: every name the bootstrap gives, and the
# names it tells the stacks to use, follow name.
run "names_everything_after_name" {
  command = apply

  variables {
    name           = "dosu"
    create_kms_key = true
    runtime        = "eks"
    eks = {
      cluster_name      = "prod"
      oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.us-west-2.amazonaws.com/id/ABCDEF"
    }
  }

  assert {
    condition     = output.name == "dosu" && output.eks.name == "dosu"
    error_message = "The bootstrap outputs its name, for the stacks and dosu-k8s-bootstrap."
  }
  assert {
    condition     = aws_iam_role.manager.name == "dosu-manager" && alltrue([for k, p in aws_iam_policy.manager : startswith(p.name, "dosu-manager-")])
    error_message = "The manager role and its policies are named after name."
  }
  assert {
    condition     = aws_iam_policy.manager["access"].description == "What Dosu may do to run the installation: access. Created by dosu-aws-bootstrap; see permissions.tf there."
    error_message = "A new installation's policies describe the module by its name."
  }
  assert {
    condition     = aws_eks_access_entry.manager[0].user_name == "dosu-manager:{{SessionName}}" && aws_eks_access_entry.manager[0].kubernetes_groups == toset(["dosu:manager"])
    error_message = "The access entry's user and group are named after name."
  }
  assert {
    condition     = output.eks.namespace == "dosu" && output.eks.manager_group == "dosu:manager"
    error_message = "The namespace and manager group default to name."
  }
  assert {
    condition     = aws_iam_role.task["seshi"].name == "dosu-seshi" && aws_iam_role.secrets[0].name == "dosu-secrets" && aws_iam_role.seshi_sql.name == "dosu-seshi-sql"
    error_message = "The runtime roles are named after name."
  }
  assert {
    condition     = output.state_bucket == "dosu-tofu-state-123456789012-us-west-2" && output.session_bucket == "dosu-sessions-123456789012-us-west-2" && output.search_bucket == "dosu-search-123456789012-us-west-2"
    error_message = "The buckets' default names start with name."
  }
  assert {
    condition     = output.database_identifier == "dosu-postgres" && output.cluster_name == "dosu" && output.log_group_prefix == "/dosu"
    error_message = "The database, cluster and log groups the stacks make are named after name."
  }
  assert {
    condition     = output.secret_names["ADX_LICENSE_KEY"] == "dosu-license-key" && output.secret_names["POSTGRES_PASSWORD"] == "dosu-postgres-password"
    error_message = "The secrets are named after name."
  }
  assert {
    condition     = aws_kms_alias.this[0].name == "alias/dosu"
    error_message = "The key's alias is name."
  }
}

run "rejects_a_bad_name" {
  command = plan

  variables {
    name = "Dosu-AWS"
  }

  expect_failures = [var.name]
}
