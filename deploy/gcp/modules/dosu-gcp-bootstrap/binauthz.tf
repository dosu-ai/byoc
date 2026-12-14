# Org policies for Cloud Run, and the Binary Authorization policy. Only
# images Dosu has signed can run. dosu-manager holds no
# binaryauthorization.* or orgpolicy.* permission, so it can change neither
# the policy nor the requirement that Cloud Run apply it.

# The policy replaces the project's whole policy. binauthz_policy = false
# leaves it alone, on GKE only: Cloud Run's org policy (below) points every
# service at it.
resource "google_binary_authorization_policy" "this" {
  count = var.binauthz_policy ? 1 : 0

  project = var.project_id

  # Lets Google-maintained system images through, which GKE needs. On GKE
  # the policy applies once the cluster turns Binary Authorization on
  # (evaluation mode PROJECT_SINGLETON_POLICY_ENFORCE): then only images Dosu
  # signed run anywhere in it.
  global_policy_evaluation_mode = "ENABLE"

  default_admission_rule {
    evaluation_mode         = "REQUIRE_ATTESTATION"
    enforcement_mode        = var.binauthz_enforcement_mode
    require_attestations_by = var.binauthz_attestors
  }

  depends_on = [google_project_service.this]

  lifecycle {
    precondition {
      condition     = length(var.binauthz_attestors) > 0
      error_message = "binauthz_attestors needs at least one of Dosu's attestors (or, on GKE, set binauthz_policy = false)."
    }
  }
}

# Cloud Run checks images only for services, jobs and worker pools that ask
# for it. This policy makes every one of them ask, so it is not dosu-manager's
# choice.
resource "google_org_policy_policy" "run_binauthz" {
  count = var.require_binauthz_on_cloud_run && var.runtime == "cloudrun" ? 1 : 0

  name   = "projects/${var.project_id}/policies/run.allowedBinaryAuthorizationPolicies"
  parent = "projects/${var.project_id}"

  spec {
    rules {
      values {
        allowed_values = ["default"]
      }
    }
  }

  depends_on = [google_project_service.this]
}

# With invoker_access = "check_off", the installation's services run with the invoker
# check off (the load balancer can't authenticate to them; their ingress
# keeps out everything but it and the VPC). An organization that enforces
# run.managed.requireInvokerIam refuses such services, so this project is
# exempted.
resource "google_org_policy_policy" "run_invoker_check" {
  count = var.invoker_access == "check_off" && var.runtime == "cloudrun" ? 1 : 0

  name   = "projects/${var.project_id}/policies/run.managed.requireInvokerIam"
  parent = "projects/${var.project_id}"

  spec {
    rules {
      enforce = "FALSE"
    }
  }

  depends_on = [google_project_service.this]
}
