# The support window: while you keep it open, dosu-manager may read the installation's
# workloads' logs, so Dosu can debug a failed install or an incident without
# asking you for each one. Only you open it (support_window_expires), and it
# closes by itself at that time: the grant's condition stops matching, and
# the next plan removes the grant and the view.
#
# Through a log view on the _Default bucket that holds only the installation's workloads'
# entries (the adx namespace's containers on GKE, the Cloud Run services,
# jobs and worker pools otherwise), not the project's logs: no audit log (the
# _Required bucket's Admin Activity logs, Data Access logs), and no other
# workload's. Logs only. The window adds nothing in the cluster
# (dosu-k8s-bootstrap's Role doesn't change, and exec stays refused) and no
# data: no bucket object, secret value or database. Not in dosuManager, which
# withholds logging.logEntries.* (guardrails.tf), but roles/logging.viewAccessor
# under a condition that names the view and the time.
#
# Reading a view is a Data Access (DATA_READ) operation of Cloud Logging, which
# the audit log records only where you have turned those logs on.

locals {
  support_window_max_hours = 168

  # Open until it expires. Past its time, the binding is dropped rather than
  # left in place, matching nothing.
  support_window_open = var.support_window_expires == null ? false : (
    var.dosu_access && timecmp(var.support_window_expires, plantimestamp()) > 0
  )

  support_bucket  = "projects/${var.project_id}/locations/${var.support_window_log_location}/buckets/_Default"
  support_view_id = "${var.name}-support"
  support_view    = "${local.support_bucket}/views/${local.support_view_id}"

  # The installation's workloads' entries, and nothing else in the project.
  support_view_filter = local.gke ? join(" AND ", [
    "resource.type=\"k8s_container\"",
    "resource.labels.cluster_name=\"${var.gke.cluster_name}\"",
    "resource.labels.namespace_name=\"${local.namespace}\"",
    ]) : join(" OR ", [
    "resource.type=\"cloud_run_revision\"",
    "resource.type=\"cloud_run_job\"",
    "resource.type=\"cloud_run_worker_pool\"",
  ])
}

resource "google_logging_log_view" "support" {
  count = local.support_window_open ? 1 : 0

  name        = local.support_view_id
  bucket      = local.support_bucket
  description = "The installation's workloads' logs, which Dosu may read during a support window. Created by dosu-gcp-bootstrap; see support.tf there."
  filter      = local.support_view_filter

  depends_on = [google_project_service.this]
}

resource "google_project_iam_member" "manager_support_logs" {
  count = local.support_window_open ? 1 : 0

  project = var.project_id
  role    = "roles/logging.viewAccessor"
  member  = google_service_account.manager.member

  # An install named adx keeps the condition's old text: changing it
  # replaces the binding, which would close and reopen the window.
  condition {
    title       = "${var.name == "adx" ? "ADX" : "Dosu"} support window"
    description = "Dosu may read ${var.name == "adx" ? "ADX's" : "the installation's"} workloads' logs (log view ${local.support_view_id}) until ${var.support_window_expires}. Opened by you in ${var.name == "adx" ? "adx" : "dosu"}-gcp-bootstrap (support_window_expires)."
    expression  = "resource.name == \"${local.support_view}\" && request.time < timestamp(\"${var.support_window_expires}\")"
  }

  lifecycle {
    precondition {
      condition     = timecmp(var.support_window_expires, timeadd(plantimestamp(), "${local.support_window_max_hours}h")) <= 0
      error_message = "support_window_expires is more than 7 days away. Open the window for 7 days at most, and open it again if Dosu needs more time."
    }
  }

  depends_on = [google_logging_log_view.support]
}
