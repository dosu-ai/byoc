# A Shared VPC: the installation's workloads use subnets of a host project. dosu-manager
# and the Cloud Run service agent (for Direct VPC egress) may use the named
# subnets and nothing else in the host project. The host project's own setup
# (private services access for Cloud SQL, a proxy-only subnet for an internal
# load balancer, firewall rules) stays with the network's owners.

locals {
  shared_vpc_members = merge(
    { manager = google_service_account.manager.member },
    # Exists once run.googleapis.com is enabled. On GKE nothing here runs in
    # the subnets: the cluster, which exists already, does, and its service
    # agents were granted them when it was made.
    local.gke ? {} : { cloud_run_agent = "serviceAccount:service-${local.project_number}@serverless-robot-prod.iam.gserviceaccount.com" },
  )

  shared_vpc_bindings = merge([
    for subnet in var.shared_vpc_subnets : {
      for who, member in local.shared_vpc_members :
      "${subnet.project}/${subnet.region}/${subnet.name} ${who}" => {
        subnet = subnet
        member = member
      }
    }
  ]...)
}

resource "google_compute_subnetwork_iam_member" "shared_vpc" {
  for_each = local.shared_vpc_bindings

  project    = each.value.subnet.project
  region     = each.value.subnet.region
  subnetwork = each.value.subnet.name
  role       = "roles/compute.networkUser"
  member     = each.value.member

  depends_on = [google_project_service.this]
}
