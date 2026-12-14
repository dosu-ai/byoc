# The roles the installation's workloads run as, and their access. All of it is granted
# here, by you, so dosu-manager changes no IAM: it can only hand these roles to
# ECS tasks and the job runner.
#
# On ECS each workload has two roles. ECS uses the execution role to start
# the task: pull the image, write its logs and read the secrets it injects as
# environment variables. The task role is what the workload's own code runs
# as, and holds only what that code calls: seshi's bucket, and for the jobs,
# Secret Manager and RDS.
#
# On EKS only the workloads whose code calls AWS get a role (seshi,
# seshi-worker and migrate, and the API and the worker with bedrock_access),
# through EKS Pod Identity (eks.tf). There are no
# execution roles: the kubelet pulls images, and Secrets reach pods through
# Kubernetes.

locals {
  # injects: the secrets ECS puts in the workload's environment, by variable
  # ("*" for every Dosu secret). A task starts only if its execution role
  # reads every secret it injects.
  # api_secrets: the secrets the workload's code reads and writes through
  # the API, by prefix after "adx-" ("" for every Dosu secret).
  workloads = {
    api = {
      description     = "Dosu API"
      injects         = ["*"]
      api_secrets     = null
      sessions        = false
      search          = null
      assume_sql_role = false
      database_init   = false
      bedrock         = true
    }
    worker = {
      description     = "Dosu DBOS worker"
      injects         = ["*"]
      api_secrets     = null
      sessions        = false
      search          = null
      assume_sql_role = false
      database_init   = false
      bedrock         = true
    }
    # seshi API (--roles api) and the job that makes seshi's admin and service
    # tokens (writing dosu-seshi- secrets only via its task role). Only
    # ADX_SEALING_KEY is injected at task start. Reads and writes sessions,
    # reads the search bucket only, and may assume dosu-seshi-sql for DuckDB SQL.
    seshi = {
      description     = "Dosu seshi"
      injects         = ["ADX_SEALING_KEY"]
      api_secrets     = "seshi-"
      sessions        = true
      search          = "read"
      assume_sql_role = true
      database_init   = false
      bedrock         = false
    }
    # seshi indexer (--roles worker): single writer for the LanceDB search index.
    seshi_worker = {
      description     = "Dosu seshi worker"
      injects         = ["ADX_SEALING_KEY"]
      api_secrets     = null
      sessions        = true
      search          = "write"
      assume_sql_role = false
      database_init   = false
      bedrock         = false
    }
    auth = {
      description     = "Dosu auth (GoTrue)"
      injects         = ["SUPABASE_AUTH_ADMIN_PASSWORD", "JWT_SECRET", "GOTRUE_JWT_KEYS", "GOTRUE_SAML_PRIVATE_KEY", "GOOGLE_CLIENT_SECRET"]
      api_secrets     = null
      sessions        = false
      search          = null
      assume_sql_role = false
      database_init   = false
      bedrock         = false
    }
    dashboard = {
      description     = "Dosu dashboard"
      injects         = ["SUPABASE_PUBLISHABLE_KEY"]
      api_secrets     = null
      sessions        = false
      search          = null
      assume_sql_role = false
      database_init   = false
      bedrock         = false
    }
    # Runs the first-run job, which generates the installation's secrets and sets the
    # postgres password (database_init), and the migrations.
    migrate = {
      description     = "Dosu migrate and first-run jobs"
      injects         = ["*"]
      api_secrets     = ""
      sessions        = false
      search          = null
      assume_sql_role = false
      database_init   = true
      bedrock         = false
    }
  }

  # The workloads whose code calls AWS, and so needs a task policy.
  has_task_policy = { for name, w in local.workloads : name => w.api_secrets != null || w.sessions || w.search != null || w.assume_sql_role || w.database_init || (w.bedrock && var.bedrock_access) }

  # The workloads that get a role: all of them on ECS, those whose code calls
  # AWS on EKS.
  runtime_workloads = {
    for name, w in local.workloads : name => w
    if !local.eks || local.has_task_policy[name]
  }

  secret_arn_prefix = "${local.arn}:secretsmanager:${local.in_region}:secret:${local.name}-"

  # ECS assumes these roles for tasks in this account and region only.
  ecs_tasks_trust = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = local.account_id }
        ArnLike      = { "aws:SourceArn" = "${local.arn}:ecs:${local.in_region}:*" }
      }
    }]
  })

  # Decrypting the secrets with the CMEK key, if any, through Secrets
  # Manager only.
  secrets_kms = [for s in [{
    Sid       = "SecretsKey"
    Effect    = "Allow"
    Action    = ["kms:Decrypt", "kms:GenerateDataKey"]
    Resource  = local.kms_key_arn
    Condition = { StringEquals = { "kms:ViaService" = "secretsmanager.${local.region}.amazonaws.com" } }
  }] : s if local.use_kms]

  execution_policies = { for name, w in local.workloads : name => concat(
    [
      {
        Sid      = "Logs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${local.arn}:logs:${local.in_region}:log-group:${local.log_group_prefix}/*"
      },
      {
        # Images from a mirror in this account's ECR, if the installation's come from one.
        Sid      = "PullImages"
        Effect   = "Allow"
        Action   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
        Resource = "${local.arn}:ecr:${local.in_region}:repository/*"
      },
      {
        Sid      = "EcrToken"
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = "*"
      },
      {
        Sid      = "InjectSecrets"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = w.injects == ["*"] ? [for s in aws_secretsmanager_secret.this : s.arn] : [for env in w.injects : aws_secretsmanager_secret.this[env].arn]
      },
    ],
    local.secrets_kms,
  ) }

  task_policies = { for name, w in local.runtime_workloads : name => concat(
    [for s in concat(
      [{
        Sid      = "Secrets"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue", "secretsmanager:PutSecretValue", "secretsmanager:DescribeSecret"]
        Resource = "${local.secret_arn_prefix}${w.api_secrets == null ? "" : w.api_secrets}*"
      }],
      local.secrets_kms,
    ) : s if w.api_secrets != null],
    [for s in concat(
      [
        {
          Sid       = "SessionBucket"
          Effect    = "Allow"
          Action    = ["s3:ListBucket", "s3:GetBucketLocation"]
          Resource  = "${local.arn}:s3:::${local.session_bucket_name}"
          Condition = { Bool = { "aws:SecureTransport" = "true" } }
        },
        {
          Sid       = "SessionObjects"
          Effect    = "Allow"
          Action    = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"]
          Resource  = "${local.arn}:s3:::${local.session_bucket_name}/*"
          Condition = { Bool = { "aws:SecureTransport" = "true" } }
        },
      ],
      [for s in [{
        Sid       = "SessionKey"
        Effect    = "Allow"
        Action    = ["kms:Decrypt", "kms:GenerateDataKey"]
        Resource  = local.kms_key_arn
        Condition = { StringEquals = { "kms:ViaService" = "s3.${local.region}.amazonaws.com" } }
      }] : s if local.use_kms],
    ) : s if w.sessions],
    [for s in concat(
      [
        {
          Sid       = "SearchBucket"
          Effect    = "Allow"
          Action    = ["s3:ListBucket", "s3:GetBucketLocation"]
          Resource  = "${local.arn}:s3:::${local.search_bucket_name}"
          Condition = { Bool = { "aws:SecureTransport" = "true" } }
        },
        {
          Sid       = "SearchObjects"
          Effect    = "Allow"
          Action    = w.search == "write" ? ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"] : ["s3:GetObject"]
          Resource  = "${local.arn}:s3:::${local.search_bucket_name}/*"
          Condition = { Bool = { "aws:SecureTransport" = "true" } }
        },
      ],
      [for s in [{
        Sid       = "SearchKey"
        Effect    = "Allow"
        Action    = w.search == "write" ? ["kms:Decrypt", "kms:GenerateDataKey"] : ["kms:Decrypt"]
        Resource  = local.kms_key_arn
        Condition = { StringEquals = { "kms:ViaService" = "s3.${local.region}.amazonaws.com" } }
      }] : s if local.use_kms && !w.sessions],
    ) : s if w.search != null],
    [for s in [{
      Sid    = "AssumeSeshiSql"
      Effect = "Allow"
      # Under EKS Pod Identity dosu-seshi's session carries transitive session
      # tags, and chaining a role with them needs sts:TagSession too.
      Action   = concat(["sts:AssumeRole"], local.eks ? ["sts:TagSession"] : [])
      Resource = aws_iam_role.seshi_sql.arn
    }] : s if w.assume_sql_role],
    # The first-run job sets the postgres password through the RDS API, so
    # the password exists only in Secrets Manager. ModifyDBInstance on the installation's
    # instance only: it can't create or read anything else.
    [for s in [{
      Sid      = "DatabaseInit"
      Effect   = "Allow"
      Action   = ["rds:ModifyDBInstance", "rds:DescribeDBInstances"]
      Resource = "${local.arn}:rds:${local.in_region}:db:${local.database_identifier}"
    }] : s if w.database_init],
    # The models Dosu calls on Bedrock (bedrock_access): Claude, OpenAI's
    # models (through Bedrock's OpenAI-compatible API, "Mantle") and the
    # embedding models, directly or through a cross-region inference profile,
    # which routes a request to the model in any of its regions.
    [for s in [
      {
        Sid    = "BedrockModels"
        Effect = "Allow"
        Action = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
        Resource = concat(
          [for m in local.bedrock_models : "${local.arn}:bedrock:*::foundation-model/${m}"],
          ["${local.arn}:bedrock:*:${local.account_id}:inference-profile/*"],
        )
      },
      {
        Sid      = "BedrockOpenAI"
        Effect   = "Allow"
        Action   = ["bedrock-mantle:CreateInference"]
        Resource = "${local.arn}:bedrock-mantle:*:${local.account_id}:project/*"
      },
    ] : s if w.bedrock && var.bedrock_access],
  ) }

  # The model families Dosu may call on Bedrock.
  bedrock_models = ["anthropic.*", "openai.*", "cohere.embed-*", "amazon.titan-embed-*"]
}

resource "aws_iam_role" "task" {
  for_each = local.runtime_workloads

  name                 = "${local.name}-${replace(each.key, "_", "-")}"
  description          = "${each.value.description}: what its code runs as. Created by dosu-aws-bootstrap."
  assume_role_policy   = local.eks ? local.pod_identity_trust[each.key] : local.ecs_tasks_trust
  permissions_boundary = var.permissions_boundary_arn
  tags                 = local.tags
}

resource "aws_iam_role_policy" "task" {
  for_each = { for name, w in local.runtime_workloads : name => local.task_policies[name] if local.has_task_policy[name] }

  name   = local.name
  role   = aws_iam_role.task[each.key].id
  policy = jsonencode({ Version = "2012-10-17", Statement = each.value })
}

resource "aws_iam_role" "execution" {
  for_each = local.eks ? {} : local.workloads

  name                 = "${local.name}-${replace(each.key, "_", "-")}-execution"
  description          = "${each.value.description}: what ECS starts its tasks as. Created by dosu-aws-bootstrap."
  assume_role_policy   = local.ecs_tasks_trust
  permissions_boundary = var.permissions_boundary_arn
  tags                 = local.tags
}

resource "aws_iam_role_policy" "execution" {
  for_each = local.eks ? {} : local.execution_policies

  name   = local.name
  role   = aws_iam_role.execution[each.key].id
  policy = jsonencode({ Version = "2012-10-17", Statement = each.value })
}

# --- Delegated read-only role for seshi DuckDB SQL ----------------------------

# Assumed by dosu-seshi via STS to mint short-lived read-only credentials for
# DuckDB sql-worker queries over search_bucket: zero access to session_bucket,
# zero writes, zero secrets. Never passed to ECS tasks or bound to a pod.
resource "aws_iam_role" "seshi_sql" {
  name                 = "${local.name}-seshi-sql"
  description          = "Read-only role for seshi DuckDB SQL over the search bucket. Assumed by ${local.name}-seshi only. Created by dosu-aws-bootstrap."
  max_session_duration = 3600
  permissions_boundary = var.permissions_boundary_arn
  tags                 = local.tags

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "SeshiApi"
      Effect    = "Allow"
      Principal = { AWS = aws_iam_role.task["seshi"].arn }
      # TagSession for the transitive Pod Identity tags; see AssumeSeshiSql.
      Action    = concat(["sts:AssumeRole"], local.eks ? ["sts:TagSession"] : [])
      Condition = { StringEquals = { "aws:PrincipalAccount" = local.account_id } }
    }]
  })
}

resource "aws_iam_role_policy" "seshi_sql" {
  name = local.name
  role = aws_iam_role.seshi_sql.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [
        {
          Sid       = "SearchBucket"
          Effect    = "Allow"
          Action    = ["s3:ListBucket", "s3:GetBucketLocation"]
          Resource  = "${local.arn}:s3:::${local.search_bucket_name}"
          Condition = { Bool = { "aws:SecureTransport" = "true" } }
        },
        {
          Sid       = "SearchObjects"
          Effect    = "Allow"
          Action    = ["s3:GetObject"]
          Resource  = "${local.arn}:s3:::${local.search_bucket_name}/*"
          Condition = { Bool = { "aws:SecureTransport" = "true" } }
        },
      ],
      [for s in [{
        Sid       = "SearchKey"
        Effect    = "Allow"
        Action    = ["kms:Decrypt"]
        Resource  = local.kms_key_arn
        Condition = { StringEquals = { "kms:ViaService" = "s3.${local.region}.amazonaws.com" } }
      }] : s if local.use_kms],
    )
  })
}

# --- Job runner ---------------------------------------------------------------

# The Lambda function the ecs module runs the installation's jobs with during an apply: it
# starts a job's task and waits for it to stop, so the apply fails when a job
# does. It may run the installation's job task definitions in the installation's cluster, as the
# migrate and seshi roles, and nothing else. ECS only: on EKS the jobs are
# Helm hooks.
resource "aws_iam_role" "job_runner" {
  count = local.eks ? 0 : 1

  name                 = "${local.name}-job-runner"
  description          = "Runs the installation's first-run and migration jobs during an apply. Created by dosu-aws-bootstrap."
  permissions_boundary = var.permissions_boundary_arn
  tags                 = local.tags

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = { StringEquals = { "aws:SourceAccount" = local.account_id } }
    }]
  })
}

resource "aws_iam_role_policy" "job_runner" {
  count = local.eks ? 0 : 1

  name = local.name
  role = aws_iam_role.job_runner[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "RunJobs"
        Effect    = "Allow"
        Action    = ["ecs:RunTask"]
        Resource  = "${local.arn}:ecs:${local.in_region}:task-definition/${local.name}-*-job:*"
        Condition = { ArnEquals = { "ecs:cluster" = "${local.arn}:ecs:${local.in_region}:cluster/${local.cluster_name}" } }
      },
      {
        # Tags the task definition gives its tasks, as they start.
        Sid       = "TagJobs"
        Effect    = "Allow"
        Action    = ["ecs:TagResource"]
        Resource  = "${local.arn}:ecs:${local.in_region}:task/${local.cluster_name}/*"
        Condition = { StringEquals = { "ecs:CreateAction" = "RunTask" } }
      },
      {
        Sid       = "WatchJobs"
        Effect    = "Allow"
        Action    = ["ecs:DescribeTasks", "ecs:StopTask"]
        Resource  = "${local.arn}:ecs:${local.in_region}:task/${local.cluster_name}/*"
        Condition = { ArnEquals = { "ecs:cluster" = "${local.arn}:ecs:${local.in_region}:cluster/${local.cluster_name}" } }
      },
      {
        Sid    = "PassJobRoles"
        Effect = "Allow"
        Action = ["iam:PassRole"]
        Resource = [
          aws_iam_role.task["migrate"].arn,
          aws_iam_role.task["seshi"].arn,
          aws_iam_role.execution["migrate"].arn,
          aws_iam_role.execution["seshi"].arn,
        ]
        Condition = { StringEquals = { "iam:PassedToService" = "ecs-tasks.amazonaws.com" } }
      },
      {
        Sid      = "Logs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${local.arn}:logs:${local.in_region}:log-group:/aws/lambda/${local.name}-*"
      },
    ]
  })
}

moved {
  from = aws_iam_role.job_runner
  to   = aws_iam_role.job_runner[0]
}

moved {
  from = aws_iam_role_policy.job_runner
  to   = aws_iam_role_policy.job_runner[0]
}
