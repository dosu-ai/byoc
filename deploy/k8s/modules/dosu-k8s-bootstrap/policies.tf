# The deny side. RBAC can only grant, so these ValidatingAdmissionPolicies
# (GA in Kubernetes 1.30) hold every Dosu workload to its row of
# local.components, whoever creates it: dosu-manager, Helm, Argo CD, or a
# controller making pods from a template. Pod Security "restricted" on the
# namespace (main.tf) does the rest.
#
# They keep an operator from running ad-hoc code as an identity that can read
# data, and a compromised deploy path from running a foreign image. They don't
# protect against a malicious release Dosu signs: the contract and the audit
# logs do.

locals {
  policy_name = "${local.name}-${local.ns}"
  actions     = var.admission_mode == "deny" ? ["Deny"] : ["Warn", "Audit"]

  # Variables that load or run code (BASH_FUNC_ is a prefix: bash imports
  # exported functions from it).
  forbidden_env = [
    "LD_PRELOAD", "LD_LIBRARY_PATH", "LD_AUDIT", "GCONV_PATH", "PATH",
    "PYTHONPATH", "PYTHONSTARTUP", "PYTHONHOME", "PYTHONUSERBASE", "PYTHONWARNINGS", "PYTHONBREAKPOINT",
    "NODE_OPTIONS", "NODE_PATH", "BASH_ENV", "ENV", "SHELLOPTS", "BASHOPTS", "PS4",
    "PERL5OPT", "PERL5LIB", "RUBYOPT", "RUBYLIB", "JAVA_TOOL_OPTIONS", "_JAVA_OPTIONS",
  ]

  # Where a volume may not be mounted: over the image's entrypoints and code,
  # or where the dynamic loader reads its preloads.
  forbidden_mounts = ["/opt", "/usr", "/bin", "/sbin", "/lib", "/lib64", "/etc/ld.so.preload", "/etc/ld.so.conf"]

  # Pods, and every kind that holds a pod template: the template is checked
  # as it is written, and each pod again as a controller makes it. One policy
  # per path to the pod, so each expression has one type per kind.
  pod_paths = {
    pods = {
      path = "object"
      # pods/ephemeralcontainers is how ephemeral containers are added: the
      # pods resource alone doesn't match it.
      rules = [{ apiGroups = [""], apiVersions = ["v1"], resources = ["pods", "pods/ephemeralcontainers"], operations = ["CREATE", "UPDATE"] }]
    }
    templates = {
      path = "object.spec.template"
      rules = [
        { apiGroups = ["apps"], apiVersions = ["v1"], resources = ["deployments", "statefulsets", "replicasets", "daemonsets"], operations = ["CREATE", "UPDATE"] },
        { apiGroups = ["batch"], apiVersions = ["v1"], resources = ["jobs"], operations = ["CREATE", "UPDATE"] },
      ]
    }
    cronjobs = {
      path  = "object.spec.jobTemplate.spec.template"
      rules = [{ apiGroups = ["batch"], apiVersions = ["v1"], resources = ["cronjobs"], operations = ["CREATE", "UPDATE"] }]
    }
  }

  workload_validations = [
    {
      expression = "variables.component in variables.sa"
      message    = "ADX pods need an app.kubernetes.io/component label naming one of ADX's workloads (dosu-k8s-bootstrap)."
    },
    {
      expression = "!(variables.component in variables.sa) || (has(variables.spec.serviceAccountName) && variables.spec.serviceAccountName == variables.sa[variables.component])"
      message    = "This workload must run as its own ServiceAccount (dosu-k8s-bootstrap's components)."
    },
    {
      expression = "size(variables.spec.containers) == 1 && (!has(variables.spec.initContainers) || size(variables.spec.initContainers) == 0) && (!has(variables.spec.ephemeralContainers) || size(variables.spec.ephemeralContainers) == 0)"
      message    = "ADX pods run one container and no init or ephemeral containers."
    },
    {
      expression = "variables.spec.containers.all(c, has(c.image) && c.image.startsWith(${jsonencode("${var.image_repository}@sha256:")}))"
      message    = "Images must come from ${var.image_repository}, pinned by digest (@sha256:…)."
    },
    {
      expression = "!(variables.component in variables.cmd) || variables.spec.containers.all(c, has(c.command) && c.command == [variables.cmd[variables.component]] && (!has(c.args) || size(c.args) == 0))"
      message    = "Each workload runs only its own entrypoint, /opt/adx/image/run/<component>, with no arguments."
    },
    {
      expression = "variables.spec.containers.all(c, (!has(c.envFrom) || size(c.envFrom) == 0) && (!has(c.env) || c.env.all(e, !(e.name in ${jsonencode(local.forbidden_env)}) && !e.name.startsWith('BASH_FUNC_'))))"
      message    = "No envFrom, and none of ${join(", ", local.forbidden_env)} or BASH_FUNC_*."
    },
    {
      # The entrypoint is the only command: no exec probes or hooks, and no
      # working directory a module could be imported from.
      expression = join(" ", [
        "variables.spec.containers.all(c, !has(c.workingDir)",
        "&& (!has(c.livenessProbe) || !has(c.livenessProbe.exec))",
        "&& (!has(c.readinessProbe) || !has(c.readinessProbe.exec))",
        "&& (!has(c.startupProbe) || !has(c.startupProbe.exec))",
        "&& (!has(c.lifecycle) || ((!has(c.lifecycle.postStart) || !has(c.lifecycle.postStart.exec)) && (!has(c.lifecycle.preStop) || !has(c.lifecycle.preStop.exec)))))",
      ])
      message = "No exec probes, exec lifecycle hooks or workingDir: each workload runs only its own entrypoint."
    },
    {
      # An emptyDir starts empty and only the container writes it, so it may
      # go anywhere (the dashboard's Next.js cache is under /opt).
      expression = "variables.spec.containers.all(c, !has(c.volumeMounts) || c.volumeMounts.all(m, ${jsonencode(local.forbidden_mounts)}.all(p, m.mountPath != p && !m.mountPath.startsWith(p + '/')) || (has(variables.spec.volumes) && variables.spec.volumes.exists(v, v.name == m.name && has(v.emptyDir)))))"
      message    = "Only an emptyDir may be mounted at or under ${join(", ", local.forbidden_mounts)}."
    },
    {
      expression = "variables.spec.containers.all(c, !has(c.env) || c.env.all(e, !has(e.valueFrom) || !has(e.valueFrom.secretKeyRef) || (variables.component in variables.env && (e.valueFrom.secretKeyRef.name + '/' + e.valueFrom.secretKeyRef.key) in variables.env[variables.component])))"
      message    = "A workload may read only the Secret keys its row allows (dosu-k8s-bootstrap's components)."
    },
    {
      expression = join(" ", [
        "!has(variables.spec.volumes) || variables.spec.volumes.all(v,",
        "has(v.emptyDir)",
        "|| (has(v.configMap) && v.configMap.name.startsWith('${local.name}-'))",
        "|| (has(v.persistentVolumeClaim) && v.persistentVolumeClaim.claimName == ${jsonencode(local.data_claim_name)})",
        "|| (has(v.secret) && v.secret.secretName == '${local.secret}' && has(v.secret.items) && size(v.secret.items) > 0 && variables.component in variables.files && v.secret.items.all(i, i.key in variables.files[variables.component]))",
        "|| (has(v.projected) && variables.component in variables.token && v.projected.sources.all(s, !has(s.secret)))",
        # What EKS Pod Identity (or IRSA) adds to every pod it gives an IAM
        # role: a token only its audience accepts, never the API server.
        "|| (has(v.projected) && v.projected.sources.all(s, has(s.serviceAccountToken) && has(s.serviceAccountToken.audience) && s.serviceAccountToken.audience in ${jsonencode(var.cloud_token_audiences)})))",
      ])
      message = "Volumes: emptyDir, ADX's ConfigMaps, the ${local.data_claim_name} claim, the ${local.secret} keys a workload may mount, a ServiceAccount token for the jobs that write secrets, and tokens for the cloud's audiences (${join(", ", var.cloud_token_audiences)})."
    },
    {
      expression = "variables.component in variables.token || (has(variables.spec.automountServiceAccountToken) && variables.spec.automountServiceAccountToken == false)"
      message    = "Only the init and seshi-tokens jobs get a ServiceAccount token: set automountServiceAccountToken: false."
    },
  ]
}

resource "kubernetes_manifest" "workload_policy" {
  for_each = local.pod_paths

  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicy"
    metadata   = { name = "${local.policy_name}-${each.key}", labels = local.labels }
    spec = {
      failurePolicy    = "Fail"
      matchConstraints = { resourceRules = each.value.rules }
      variables = [
        { name = "spec", expression = "${each.value.path}.spec" },
        { name = "component", expression = "has(${each.value.path}.metadata.labels) && 'app.kubernetes.io/component' in ${each.value.path}.metadata.labels ? ${each.value.path}.metadata.labels['app.kubernetes.io/component'] : ''" },
        { name = "sa", expression = jsonencode({ for k, r in local.rules : k => r.sa }) },
        { name = "cmd", expression = jsonencode({ for k, r in local.rules : k => r.command }) },
        { name = "env", expression = jsonencode({ for k, r in local.rules : k => r.env }) },
        { name = "files", expression = jsonencode({ for k, r in local.rules : k => r.files }) },
        { name = "token", expression = jsonencode([for k, r in local.rules : k if r.token]) },
      ]
      validations = local.workload_validations
    }
  }
}

resource "kubernetes_manifest" "workload_binding" {
  for_each = local.pod_paths

  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicyBinding"
    metadata   = { name = "${local.policy_name}-${each.key}", labels = local.labels }
    spec = {
      policyName        = kubernetes_manifest.workload_policy[each.key].manifest.metadata.name
      validationActions = local.actions
      matchResources = {
        namespaceSelector = { matchLabels = { "kubernetes.io/metadata.name" = kubernetes_namespace_v1.adx.metadata[0].name } }
      }
    }
  }
}

locals {
  secret_writers = {
    ("system:serviceaccount:${local.ns}:${local.name}-migrate") = local.secret
    ("system:serviceaccount:${local.ns}:${local.name}-seshi")   = local.seshi_token
  }
}

# A job that may create Secrets must not make a ServiceAccount token Secret,
# which Kubernetes would fill with another ServiceAccount's token, or the
# other job's Secret.
resource "kubernetes_manifest" "secret_policy" {
  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicy"
    metadata   = { name = "${local.policy_name}-secrets", labels = local.labels }
    spec = {
      failurePolicy = "Fail"
      matchConstraints = {
        resourceRules = [
          { apiGroups = [""], apiVersions = ["v1"], resources = ["secrets"], operations = ["CREATE", "UPDATE"] },
        ]
      }
      validations = [
        {
          expression = "!has(object.type) || object.type != 'kubernetes.io/service-account-token'"
          message    = "No ServiceAccount token Secrets in ADX's namespace."
        },
        {
          # Each job creates only its own Secret, so neither can plant the
          # other's values before it runs.
          expression = "!(request.userInfo.username in ${jsonencode(local.secret_writers)}) || object.metadata.name == ${jsonencode(local.secret_writers)}[request.userInfo.username]"
          message    = "init creates only ${local.secret}, and seshi-tokens only ${local.seshi_token}."
        },
      ]
    }
  }
}

resource "kubernetes_manifest" "secret_binding" {
  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicyBinding"
    metadata   = { name = "${local.policy_name}-secrets", labels = local.labels }
    spec = {
      policyName        = kubernetes_manifest.secret_policy.manifest.metadata.name
      validationActions = local.actions
      matchResources = {
        namespaceSelector = { matchLabels = { "kubernetes.io/metadata.name" = kubernetes_namespace_v1.adx.metadata[0].name } }
      }
    }
  }
}
