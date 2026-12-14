# external-secrets mode: one namespaced SecretStore, as dosu-secrets, the only
# identity that reads the installation's secrets in the cloud. dosu-manager may create
# ExternalSecrets, but only against this store and only into the installation's two
# Secrets: never a ClusterSecretStore, another store, or a generator.

resource "kubernetes_manifest" "secret_store" {
  count = var.secrets_provider == "external-secrets" ? 1 : 0

  manifest = {
    apiVersion = var.external_secrets_api_version
    kind       = "SecretStore"
    metadata   = { name = local.name, namespace = kubernetes_namespace_v1.adx.metadata[0].name, labels = local.labels }
    spec       = { provider = var.secret_store_provider }
  }

  lifecycle {
    precondition {
      condition     = var.secret_store_provider != null
      error_message = "secrets_provider = \"external-secrets\" needs secret_store_provider."
    }
  }
}

resource "kubernetes_manifest" "external_secret_policy" {
  count = var.secrets_provider == "external-secrets" ? 1 : 0

  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicy"
    metadata   = { name = "${local.policy_name}-external-secrets", labels = local.labels }
    spec = {
      failurePolicy = "Fail"
      matchConstraints = {
        resourceRules = [
          { apiGroups = ["external-secrets.io"], apiVersions = ["*"], resources = ["externalsecrets"], operations = ["CREATE", "UPDATE"] },
        ]
      }
      validations = [
        {
          expression = "has(object.spec.secretStoreRef) && object.spec.secretStoreRef.name == '${local.name}' && (!has(object.spec.secretStoreRef.kind) || object.spec.secretStoreRef.kind == 'SecretStore')"
          message    = "ExternalSecrets here read only through the SecretStore ${local.name}."
        },
        {
          expression = "(!has(object.spec.data) || object.spec.data.all(d, !has(d.sourceRef))) && (!has(object.spec.dataFrom) || object.spec.dataFrom.all(d, !has(d.sourceRef)))"
          message    = "No sourceRef: no other store and no generators."
        },
        {
          expression = "(has(object.spec.target) && has(object.spec.target.name) ? object.spec.target.name : object.metadata.name) in ['${local.secret}', '${local.seshi_token}']"
          message    = "ExternalSecrets here write only ${local.secret} and ${local.seshi_token}."
        },
        {
          # A template's templateFrom reads any Secret or ConfigMap in the
          # namespace into the target.
          expression = "!has(object.spec.target) || !has(object.spec.target.template)"
          message    = "No target.template: it can copy other Secrets into ADX's."
        },
        {
          # A generic target writes the secrets into another kind of object
          # (a ConfigMap, any custom resource), where Secret RBAC and
          # encryption at rest don't reach them.
          expression = "!has(object.spec.target) || !has(object.spec.target.manifest)"
          message    = "No target.manifest: ADX's secrets go only into Secrets."
        },
      ]
    }
  }
}

resource "kubernetes_manifest" "external_secret_binding" {
  count = var.secrets_provider == "external-secrets" ? 1 : 0

  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicyBinding"
    metadata   = { name = "${local.policy_name}-external-secrets", labels = local.labels }
    spec = {
      policyName        = kubernetes_manifest.external_secret_policy[0].manifest.metadata.name
      validationActions = local.actions
      matchResources = {
        namespaceSelector = { matchLabels = { "kubernetes.io/metadata.name" = kubernetes_namespace_v1.adx.metadata[0].name } }
      }
    }
  }
}
