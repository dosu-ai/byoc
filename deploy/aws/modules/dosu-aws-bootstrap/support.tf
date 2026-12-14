# The support window: while you keep it open, dosu-manager may read the installation's
# CloudWatch log groups, so Dosu can debug a failed install or an incident
# without asking you for each log. Only you open it (support_window_expires),
# and it closes by itself at that time: the allow below stops matching, and
# NoLogReadsAfterWindow denies every read. Groups outside the window stay
# denied throughout (NoLogReads). The next plan after that time removes the
# policy and puts the closed denies back.
#
# Logs only. The window adds nothing in the cluster (dosu-k8s-bootstrap's Role
# doesn't change, and exec stays refused) and no data: no bucket object,
# secret value or database. Unmasking, exporting, live tail and streaming
# logs stay denied (NoLogContents). With a permissions boundary, it must allow these
# reads too.
#
# On ECS, the installation's tasks and the job runner log to the groups below. On EKS the
# containers' logs reach CloudWatch only if you ship them there, and you name
# the groups that hold the installation's namespace's (support_window_log_groups).

locals {
  support_window_max_hours = 168

  # Open until it expires. Past its time, the policy is dropped rather than
  # left in place, matching nothing.
  support_window_open = var.support_window_expires == null ? false : (
    var.dosu_access && timecmp(var.support_window_expires, plantimestamp()) > 0
  )

  # The groups the window covers. On ECS, the installation's own. On EKS no default:
  # Container Insights' application group holds every namespace's logs, so
  # you name a group that holds only the installation's.
  support_window_log_groups = var.support_window_log_groups != null ? var.support_window_log_groups : (local.eks ? [] : [
    "${local.log_group_prefix}/*",
    "/aws/lambda/${local.name}-*",
  ])

  # Each group's ARN, and its streams': actions authorize against one or the
  # other.
  support_window_log_arns = flatten([
    for g in local.support_window_log_groups : [
      "${local.arn}:logs:${local.in_region}:log-group:${g}",
      "${local.arn}:logs:${local.in_region}:log-group:${g}:*",
    ]
  ])

  # Reading log contents, which the guardrails deny (NoLogReads).
  log_read_actions = ["logs:GetLogEvents", "logs:FilterLogEvents", "logs:StartQuery"]
  # Fetched by an ID, which IAM can't scope by log group: a query's results,
  # and the records its results point to.
  log_result_actions = ["logs:GetQueryResults", "logs:GetLogRecord"]

  # The guardrails' denies on reading logs. Closed: every read, everywhere.
  # Open: reads outside the window's groups, always; and every read once it
  # has closed, whether or not anyone applies.
  no_log_reads = concat([
    for st in [
      {
        Sid         = "NoLogReads"
        Effect      = "Deny"
        Action      = local.log_read_actions
        NotResource = local.support_window_log_arns
      },
      {
        Sid       = "NoLogReadsAfterWindow"
        Effect    = "Deny"
        Action    = concat(local.log_read_actions, local.log_result_actions)
        Resource  = "*"
        Condition = { DateGreaterThan = { "aws:CurrentTime" = var.support_window_expires } }
      },
    ] : st if local.support_window_open
    ], [
    for st in [
      {
        Sid      = "NoLogReads"
        Effect   = "Deny"
        Action   = concat(local.log_read_actions, local.log_result_actions)
        Resource = "*"
      },
    ] : st if !local.support_window_open
  ])
}

resource "aws_iam_policy" "manager_support_window" {
  count = local.support_window_open ? 1 : 0

  # Descriptions: see legacy_policy_text in main.tf.
  name        = "${local.name}-manager-support-window"
  description = "Dosu may read ${local.legacy_policy_text ? "ADX's" : "the installation's"} logs until ${var.support_window_expires}. Opened by you in ${local.policy_creator} (support_window_expires)."
  tags        = local.tags

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "ReadAdxLogs"
        Effect    = "Allow"
        Action    = concat(local.log_read_actions, ["logs:DescribeLogStreams"])
        Resource  = local.support_window_log_arns
        Condition = { DateLessThan = { "aws:CurrentTime" = var.support_window_expires } }
      },
      {
        # By query ID, which IAM can't scope: StartQuery above decides which
        # groups a query reads, and without DescribeQueries Dosu learns only
        # the IDs of its own queries.
        Sid       = "QueryResults"
        Effect    = "Allow"
        Action    = local.log_result_actions
        Resource  = "*"
        Condition = { DateLessThan = { "aws:CurrentTime" = var.support_window_expires } }
      },
    ]
  })

  lifecycle {
    precondition {
      condition     = length(local.support_window_log_groups) > 0
      error_message = "On EKS, name the log groups the support window covers in support_window_log_groups: groups that hold only the installation's namespace. Container Insights' application group holds every namespace's logs."
    }
    precondition {
      condition     = timecmp(var.support_window_expires, timeadd(plantimestamp(), "${local.support_window_max_hours}h")) <= 0
      error_message = "support_window_expires is more than 7 days away. Open the window for 7 days at most, and open it again if Dosu needs more time."
    }
  }
}

resource "aws_iam_role_policy_attachment" "manager_support_window" {
  count = local.support_window_open ? 1 : 0

  role       = aws_iam_role.manager.name
  policy_arn = aws_iam_policy.manager_support_window[0].arn
}
