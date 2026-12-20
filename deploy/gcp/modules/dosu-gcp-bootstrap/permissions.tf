# The permissions of the dosuManager custom role: what Dosu can do in this
# project when it acts as dosu-manager.
#
# Every permission is one the installation's base and runtime modules use. What the role
# must never hold is in guardrails.tf, and a plan fails if this list breaks it.
# scripts/check-role-permissions.sh checks that each one can be used in a
# custom role.
#
# Grants made by the bootstrap and not through this role:
#   - actAs on the runtime service accounts, on Cloud Run (runtime.tf);
#   - on GKE, roles/container.clusterViewer (gke.tf);
#   - read/write on the OpenTofu state bucket (state.tf);
#   - networkUser on named Shared VPC subnets (network.tf).

locals {
  manager_permission_groups = {
    # Read the project and call its APIs. Turning services on or off is not
    # here: the bootstrap enables every service Dosu needs.
    project = [
      "resourcemanager.projects.get",
      "serviceusage.services.get",
      "serviceusage.services.list",
      "serviceusage.services.use",
      "iam.serviceAccounts.get",
      "iam.serviceAccounts.list",
    ]

    # Cloud SQL instances, databases and backups. No connect, login, export,
    # import, executeSql or clone: none of them is needed to run the instance,
    # and each one reads or copies the data. Users can be listed, not changed:
    # The installation's first-run job sets the postgres password (adxDatabaseInit), so
    # Dosu cannot reset it.
    cloud_sql = [
      "cloudsql.instances.create",
      "cloudsql.instances.delete",
      "cloudsql.instances.get",
      "cloudsql.instances.list",
      "cloudsql.instances.update",
      "cloudsql.instances.restart",
      "cloudsql.instances.restoreBackup",
      "cloudsql.databases.create",
      "cloudsql.databases.delete",
      "cloudsql.databases.get",
      "cloudsql.databases.list",
      "cloudsql.databases.update",
      "cloudsql.users.list",
      "cloudsql.backupRuns.create",
      "cloudsql.backupRuns.delete",
      "cloudsql.backupRuns.get",
      "cloudsql.backupRuns.list",
    ]

    # GCS buckets: create them and set versioning, retention, lifecycle and
    # CMEK. No storage.objects.* at all, so the session bucket's contents are
    # out of reach; the state bucket is granted on that bucket alone. No
    # setIamPolicy: the bootstrap grants seshi its access to the session bucket.
    storage = [
      "storage.buckets.create",
      "storage.buckets.delete",
      "storage.buckets.get",
      "storage.buckets.list",
      "storage.buckets.update",
    ]

    # Secret Manager: create the empty secrets and see which versions they
    # have. No versions.add: the installation's jobs and you write the values, so Dosu can
    # neither read one nor choose one (a password or signing key it
    # would then know). No setIamPolicy: the bootstrap grants the runtime
    # accounts their access.
    secret_manager = [
      "secretmanager.secrets.create",
      "secretmanager.secrets.delete",
      "secretmanager.secrets.get",
      "secretmanager.secrets.list",
      "secretmanager.secrets.update",
      "secretmanager.versions.get",
      "secretmanager.versions.list",
    ]

    # VPC, subnets (including the proxy-only subnet an internal load balancer
    # needs) and the private services access peering Cloud SQL's private IP
    # uses.
    network = [
      "compute.networks.create",
      "compute.networks.delete",
      "compute.networks.get",
      "compute.networks.list",
      "compute.networks.update",
      "compute.networks.updatePolicy",
      "compute.networks.use",
      "compute.networks.addPeering",
      "compute.networks.removePeering",
      "compute.networks.updatePeering",
      "compute.networks.listPeeringRoutes",
      "compute.subnetworks.create",
      "compute.subnetworks.delete",
      "compute.subnetworks.get",
      "compute.subnetworks.list",
      "compute.subnetworks.update",
      "compute.subnetworks.use",
      "compute.subnetworks.expandIpCidrRange",
      "compute.subnetworks.setPrivateIpGoogleAccess",
      "compute.globalAddresses.create",
      "compute.globalAddresses.createInternal",
      "compute.globalAddresses.delete",
      "compute.globalAddresses.deleteInternal",
      "compute.globalAddresses.get",
      "compute.globalAddresses.list",
      "compute.globalAddresses.setLabels",
      "compute.globalAddresses.use",
      "compute.addresses.create",
      "compute.addresses.createInternal",
      "compute.addresses.delete",
      "compute.addresses.deleteInternal",
      "compute.addresses.get",
      "compute.addresses.list",
      "compute.addresses.setLabels",
      "compute.addresses.use",
      "compute.addresses.useInternal",
      "servicenetworking.services.addPeering",
      "servicenetworking.services.get",
      "servicenetworking.operations.get",
      "compute.globalOperations.get",
      "compute.regionOperations.get",
      "compute.projects.get",
      "compute.regions.get",
      "compute.regions.list",
    ]

    # Cloud Router and Cloud NAT (NAT is configured on the router), for a
    # fixed outbound IP.
    router_nat = [
      "compute.routers.create",
      "compute.routers.delete",
      "compute.routers.get",
      "compute.routers.list",
      "compute.routers.update",
      "compute.routers.use",
    ]

    # Firewall rules.
    firewall = [
      "compute.firewalls.create",
      "compute.firewalls.delete",
      "compute.firewalls.get",
      "compute.firewalls.list",
      "compute.firewalls.update",
    ]

    # The global external load balancer (ingress = "external"): forwarding
    # rules, proxies, URL map with the routes and security headers, backend
    # services, serverless NEGs and Google-managed certificates.
    load_balancer_global = [
      "compute.globalForwardingRules.create",
      "compute.globalForwardingRules.delete",
      "compute.globalForwardingRules.get",
      "compute.globalForwardingRules.list",
      "compute.globalForwardingRules.setLabels",
      "compute.globalForwardingRules.setTarget",
      "compute.targetHttpsProxies.create",
      "compute.targetHttpsProxies.delete",
      "compute.targetHttpsProxies.get",
      "compute.targetHttpsProxies.list",
      "compute.targetHttpsProxies.setCertificateMap",
      "compute.targetHttpsProxies.setSslCertificates",
      "compute.targetHttpsProxies.setSslPolicy",
      "compute.targetHttpsProxies.setUrlMap",
      "compute.targetHttpsProxies.update",
      "compute.targetHttpsProxies.use",
      "compute.targetHttpProxies.create",
      "compute.targetHttpProxies.delete",
      "compute.targetHttpProxies.get",
      "compute.targetHttpProxies.list",
      "compute.targetHttpProxies.setUrlMap",
      "compute.targetHttpProxies.use",
      "compute.urlMaps.create",
      "compute.urlMaps.delete",
      "compute.urlMaps.get",
      "compute.urlMaps.list",
      "compute.urlMaps.update",
      "compute.urlMaps.use",
      "compute.urlMaps.validate",
      "compute.backendServices.create",
      "compute.backendServices.delete",
      "compute.backendServices.get",
      "compute.backendServices.list",
      "compute.backendServices.setSecurityPolicy",
      "compute.backendServices.update",
      "compute.backendServices.use",
      "compute.sslCertificates.create",
      "compute.sslCertificates.delete",
      "compute.sslCertificates.get",
      "compute.sslCertificates.list",
      "compute.sslPolicies.create",
      "compute.sslPolicies.delete",
      "compute.sslPolicies.get",
      "compute.sslPolicies.list",
      "compute.sslPolicies.update",
      "compute.sslPolicies.use",
    ]

    # The regional internal load balancer (ingress = "internal") for access
    # over VPN, Interconnect or Tailscale.
    load_balancer_regional = [
      "compute.forwardingRules.create",
      "compute.forwardingRules.delete",
      "compute.forwardingRules.get",
      "compute.forwardingRules.list",
      "compute.forwardingRules.setLabels",
      "compute.forwardingRules.setTarget",
      "compute.forwardingRules.use",
      "compute.regionTargetHttpsProxies.create",
      "compute.regionTargetHttpsProxies.delete",
      "compute.regionTargetHttpsProxies.get",
      "compute.regionTargetHttpsProxies.list",
      "compute.regionTargetHttpsProxies.setSslCertificates",
      "compute.regionTargetHttpsProxies.setUrlMap",
      "compute.regionTargetHttpsProxies.update",
      "compute.regionTargetHttpsProxies.use",
      "compute.regionTargetHttpProxies.create",
      "compute.regionTargetHttpProxies.delete",
      "compute.regionTargetHttpProxies.get",
      "compute.regionTargetHttpProxies.list",
      "compute.regionTargetHttpProxies.setUrlMap",
      "compute.regionTargetHttpProxies.use",
      "compute.regionUrlMaps.create",
      "compute.regionUrlMaps.delete",
      "compute.regionUrlMaps.get",
      "compute.regionUrlMaps.list",
      "compute.regionUrlMaps.update",
      "compute.regionUrlMaps.use",
      "compute.regionUrlMaps.validate",
      "compute.regionBackendServices.create",
      "compute.regionBackendServices.delete",
      "compute.regionBackendServices.get",
      "compute.regionBackendServices.list",
      "compute.regionBackendServices.setSecurityPolicy",
      "compute.regionBackendServices.update",
      "compute.regionBackendServices.use",
      "compute.regionSslCertificates.create",
      "compute.regionSslCertificates.delete",
      "compute.regionSslCertificates.get",
      "compute.regionSslCertificates.list",
      "compute.regionSslPolicies.create",
      "compute.regionSslPolicies.delete",
      "compute.regionSslPolicies.get",
      "compute.regionSslPolicies.list",
      "compute.regionSslPolicies.update",
      "compute.regionSslPolicies.use",
    ]

    # Serverless network endpoint groups: how the load balancer reaches Cloud
    # Run (and, for GKE, the zonal NEGs the Gateway creates).
    network_endpoint_groups = [
      "compute.regionNetworkEndpointGroups.create",
      "compute.regionNetworkEndpointGroups.delete",
      "compute.regionNetworkEndpointGroups.get",
      "compute.regionNetworkEndpointGroups.list",
      "compute.regionNetworkEndpointGroups.use",
    ]

    # Cloud Armor policies on the external load balancer.
    cloud_armor = [
      "compute.securityPolicies.create",
      "compute.securityPolicies.delete",
      "compute.securityPolicies.get",
      "compute.securityPolicies.list",
      # The google provider labels what it creates (goog-terraform-
      # provisioned), and a security policy takes labels in its own call.
      "compute.securityPolicies.setLabels",
      "compute.securityPolicies.update",
      "compute.securityPolicies.use",
      "compute.regionSecurityPolicies.create",
      "compute.regionSecurityPolicies.delete",
      "compute.regionSecurityPolicies.get",
      "compute.regionSecurityPolicies.list",
      "compute.regionSecurityPolicies.update",
      "compute.regionSecurityPolicies.use",
    ]

    # Certificate Manager: Google-managed certificates with DNS
    # authorization, certificate maps, and uploaded or CA-issued certificates
    # for the internal load balancer.
    certificate_manager = [
      "certificatemanager.certs.create",
      "certificatemanager.certs.delete",
      "certificatemanager.certs.get",
      "certificatemanager.certs.list",
      "certificatemanager.certs.update",
      "certificatemanager.certs.use",
      "certificatemanager.certmaps.create",
      "certificatemanager.certmaps.delete",
      "certificatemanager.certmaps.get",
      "certificatemanager.certmaps.list",
      "certificatemanager.certmaps.update",
      "certificatemanager.certmaps.use",
      "certificatemanager.certmapentries.create",
      "certificatemanager.certmapentries.delete",
      "certificatemanager.certmapentries.get",
      "certificatemanager.certmapentries.list",
      "certificatemanager.certmapentries.update",
      "certificatemanager.dnsauthorizations.create",
      "certificatemanager.dnsauthorizations.delete",
      "certificatemanager.dnsauthorizations.get",
      "certificatemanager.dnsauthorizations.list",
      "certificatemanager.dnsauthorizations.update",
      "certificatemanager.dnsauthorizations.use",
      "certificatemanager.certissuanceconfigs.create",
      "certificatemanager.certissuanceconfigs.delete",
      "certificatemanager.certissuanceconfigs.get",
      "certificatemanager.certissuanceconfigs.list",
      "certificatemanager.certissuanceconfigs.use",
      "certificatemanager.operations.get",
      "certificatemanager.operations.list",
    ]

    # Cloud DNS: a zone in this project when the module creates one, and the
    # records for the installation's hostname and certificate authorization. A zone in
    # another project needs its own grant there.
    cloud_dns = [
      "dns.managedZones.create",
      "dns.managedZones.delete",
      "dns.managedZones.get",
      "dns.managedZones.list",
      "dns.managedZones.update",
      "dns.networks.bindPrivateDNSZone",
      "dns.resourceRecordSets.create",
      "dns.resourceRecordSets.delete",
      "dns.resourceRecordSets.get",
      "dns.resourceRecordSets.list",
      "dns.resourceRecordSets.update",
      "dns.changes.create",
      "dns.changes.get",
      "dns.changes.list",
    ]

    # Artifact Registry: the remote repository that proxies ghcr.io, and
    # reading the installation's images in it. Cloud Run refuses to deploy an image its
    # deployer can't read. Nothing to push or delete images, and no
    # setIamPolicy.
    artifact_registry = [
      "artifactregistry.repositories.create",
      "artifactregistry.repositories.delete",
      "artifactregistry.repositories.downloadArtifacts",
      "artifactregistry.repositories.get",
      "artifactregistry.repositories.list",
      "artifactregistry.repositories.update",
    ]

    # Alert policies, uptime checks, their notification channels, and the
    # log-based metrics some alerts count. Metrics can be read; logs cannot,
    # since they may hold customer data.
    monitoring = [
      "monitoring.alertPolicies.create",
      "monitoring.alertPolicies.delete",
      "monitoring.alertPolicies.get",
      "monitoring.alertPolicies.list",
      "monitoring.alertPolicies.update",
      "monitoring.uptimeCheckConfigs.create",
      "monitoring.uptimeCheckConfigs.delete",
      "monitoring.uptimeCheckConfigs.get",
      "monitoring.uptimeCheckConfigs.list",
      "monitoring.uptimeCheckConfigs.update",
      "monitoring.notificationChannels.create",
      "monitoring.notificationChannels.delete",
      "monitoring.notificationChannels.get",
      "monitoring.notificationChannels.list",
      "monitoring.notificationChannels.update",
      "monitoring.timeSeries.list",
      "logging.logMetrics.create",
      "logging.logMetrics.delete",
      "logging.logMetrics.get",
      "logging.logMetrics.list",
      "logging.logMetrics.update",
    ]
  }

  # Permissions only one runtime needs.
  runtime_permission_groups = {
    # GKE: dosu-manager reaches the cluster through
    # roles/container.clusterViewer (gke.tf), which lets it find the cluster's
    # endpoint and nothing more; what it may do inside is dosu-k8s-bootstrap's
    # Role. No container.* permission goes in this role (guardrails.tf): most
    # of them act on Kubernetes objects directly, around that Role.
    #
    # The google provider's google_container_cluster data source, which the
    # app stack reads the endpoint through, also lists each node pool's
    # instance group managers, and fails without this. Read-only.
    gke = [
      "compute.instanceGroupManagers.list",
    ]

    # Cloud Run services (dashboard, api, auth, seshi), the DBOS worker pool,
    # and the migrate and first-run jobs.
    #
    # run.services.setIamPolicy is the one IAM write Cloud Run needs: turning
    # off the invoker check, so the load balancer can reach the services, is
    # gated on it. It controls who may call a service, not data access.
    #
    # run.jobs.runWithOverrides is left out: a job runs as deployed.
    cloudrun = [
      "run.services.create",
      "run.services.delete",
      "run.services.get",
      "run.services.list",
      "run.services.update",
      "run.services.getIamPolicy",
      "run.services.setIamPolicy",
      "run.revisions.delete",
      "run.revisions.get",
      "run.revisions.list",
      "run.jobs.create",
      "run.jobs.delete",
      "run.jobs.get",
      "run.jobs.list",
      "run.jobs.update",
      "run.jobs.run",
      "run.executions.cancel",
      "run.executions.delete",
      "run.executions.get",
      "run.executions.list",
      "run.tasks.get",
      "run.tasks.list",
      "run.workerpools.create",
      "run.workerpools.delete",
      "run.workerpools.get",
      "run.workerpools.list",
      "run.workerpools.update",
      "run.operations.get",
      "run.operations.list",
      "run.locations.list",
    ]
  }

  manager_permissions = sort(distinct(concat(
    flatten(values(local.manager_permission_groups)),
    local.runtime_permission_groups[var.runtime],
  )))
}
