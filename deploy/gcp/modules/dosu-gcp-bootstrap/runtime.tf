# The accounts the installation's workloads run as, and their access. All of it is granted
# here, by the customer, so dosu-manager never changes IAM: it can only deploy
# workloads that run as these accounts.

locals {
  # The API and the worker call the models on Vertex AI as themselves when
  # Dosu reaches its models there (vertex_ai_access): Claude, OpenAI's partner
  # models and Gemini's embeddings, in this project only.
  vertex_roles = var.vertex_ai_access ? ["roles/aiplatform.user"] : []

  # Every workload writes logs, metrics and traces.
  observability_roles = [
    "roles/logging.logWriter",
    "roles/monitoring.metricWriter",
    "roles/cloudtrace.agent",
  ]

  # Every Dosu secret has this prefix (the base module names them).
  secret_prefix = "${var.name}-"

  # What each account reads and writes, as Secret Manager secret IDs after
  # the prefix: "*" for every Dosu secret, else the environment variables it
  # mounts, named as the base module names them (ADX_SESHI_ADMIN_TOKEN is
  # dosu-seshi-admin-token). Most are the deploy's: a service can only start
  # if its account reads every secret it mounts.
  all_runtime_accounts = {
    api = {
      display_name = "Dosu API"
      roles        = concat(local.gke ? [] : ["roles/cloudsql.client"], local.vertex_roles)
      reads        = ["*"]
      writes       = null
      sessions     = false
      search       = null
      workload     = true
    }
    worker = {
      display_name = "Dosu DBOS worker"
      roles        = concat(local.gke ? [] : ["roles/cloudsql.client"], local.vertex_roles)
      reads        = ["*"]
      writes       = null
      sessions     = false
      search       = null
      workload     = true
    }
    # seshi API (--roles api) and the job that makes seshi's admin and service
    # tokens (writing dosu-seshi- secrets only). Reads and writes sessions, reads
    # the search index only, and may mint short-lived tokens for dosu-seshi-sql.
    seshi = {
      display_name = "Dosu seshi"
      roles        = []
      reads        = ["ADX_SESHI_ADMIN_TOKEN", "ADX_SESHI_SERVICE_TOKEN", "ADX_SESHI_SQL_TOKEN", "ADX_SEALING_KEY"]
      writes       = "seshi-"
      sessions     = true
      search       = "viewer"
      workload     = true
    }
    # seshi indexer (--roles worker): single writer for the LanceDB search index.
    seshi_worker = {
      display_name = "Dosu seshi worker"
      roles        = []
      reads        = ["ADX_SEALING_KEY"]
      writes       = null
      sessions     = true
      search       = "user"
      workload     = true
    }
    # Delegated read-only identity impersonated by dosu-seshi for DuckDB
    # sql-worker queries: read-only access to search_bucket, nothing else.
    seshi_sql = {
      display_name = "Dosu seshi SQL reader"
      roles        = []
      reads        = []
      writes       = null
      sessions     = false
      search       = "viewer"
      workload     = false
    }
    auth = {
      display_name = "Dosu auth (GoTrue)"
      roles        = ["roles/cloudsql.client"]
      reads        = ["SUPABASE_AUTH_ADMIN_PASSWORD", "JWT_SECRET", "GOTRUE_JWT_KEYS", "GOTRUE_SAML_PRIVATE_KEY", "GOOGLE_CLIENT_SECRET"]
      writes       = null
      sessions     = false
      search       = null
      workload     = true
    }
    dashboard = {
      display_name = "Dosu dashboard"
      roles        = []
      reads        = ["SUPABASE_PUBLISHABLE_KEY"]
      writes       = null
      sessions     = false
      search       = null
      workload     = true
    }
    # Runs the first-run job, which generates the installation's secrets into Secret
    # Manager and sets the postgres password (adxDatabaseInit), and the
    # migrations.
    migrate = {
      display_name = "Dosu migrate and first-run jobs"
      roles        = ["roles/cloudsql.client"]
      reads        = ["*"]
      writes       = ""
      sessions     = false
      search       = null
      workload     = true
    }
    # GKE only: the External Secrets Operator reads the installation's secrets as this
    # account, through the SecretStore dosu-k8s-bootstrap makes, and copies
    # them into the namespace. Reads only.
    secrets = {
      display_name = "Dosu secrets reader (External Secrets Operator)"
      roles        = []
      reads        = ["*"]
      writes       = null
      sessions     = false
      search       = null
      workload     = false
    }
  }

  # On Cloud Run every workload has an account. On GKE only those that call
  # Google's APIs do: the others get their secrets from the namespace and
  # reach Cloud SQL by its private IP with a password.
  # The API and the worker call Google's APIs only for Vertex AI's models
  # (vertex_ai_access), and on GKE their accounts hold that role alone.
  gke_accounts = concat(["seshi", "seshi_worker", "seshi_sql", "migrate", "secrets"], var.vertex_ai_access ? ["api", "worker"] : [])
  runtime_accounts = {
    for name, account in local.all_runtime_accounts : name => account
    if local.gke ? contains(local.gke_accounts, name) : name != "secrets"
  }
  # On GKE the API and the worker get their secrets from the namespace.
  reads_secrets = { for name, account in local.runtime_accounts : name => length(account.reads) > 0 && !(local.gke && contains(["api", "worker"], name)) }

  secrets_path = "projects/${local.project_number}/secrets/${local.secret_prefix}"

  # IAM conditions keep the secret and bucket grants to the installation's own secrets and
  # buckets, even though they are made on the project. A secret named exactly
  # is matched with its versions' trailing slash.
  read_conditions = { for name, account in local.runtime_accounts : name => {
    title       = "ADX secrets only"
    description = account.reads == ["*"] ? "Secrets whose ID starts with ${local.secret_prefix}" : "${length(account.reads)} ADX secrets"
    expression = account.reads == ["*"] ? "resource.name.startsWith(\"${local.secrets_path}\")" : join(" || ", [
      for env in account.reads : "resource.name.startsWith(\"${local.secrets_path}${lower(replace(trimprefix(env, "ADX_"), "_", "-"))}/\")"
    ])
  } if local.reads_secrets[name] }
  sessions_condition = {
    title       = "ADX session bucket only"
    description = "The bucket ${local.session_bucket_name} and its objects"
    expression  = "resource.name == \"projects/_/buckets/${local.session_bucket_name}\" || resource.name.startsWith(\"projects/_/buckets/${local.session_bucket_name}/objects/\")"
  }
  search_condition = {
    title       = "ADX search bucket only"
    description = "The bucket ${local.search_bucket_name} and its objects"
    expression  = "resource.name == \"projects/_/buckets/${local.search_bucket_name}\" || resource.name.startsWith(\"projects/_/buckets/${local.search_bucket_name}/objects/\")"
  }

  runtime_bindings = merge([
    for name, account in local.runtime_accounts : merge(
      { for role in concat(account.workload ? local.observability_roles : [], account.roles) : "${name} ${role}" => {
        account   = name
        role      = role
        condition = null
      } },
      !local.reads_secrets[name] ? {} : { "${name} roles/secretmanager.secretAccessor" = {
        account   = name
        role      = "roles/secretmanager.secretAccessor"
        condition = local.read_conditions[name]
      } },
      account.writes == null ? {} : { "${name} roles/secretmanager.secretVersionAdder" = {
        account = name
        role    = "roles/secretmanager.secretVersionAdder"
        condition = {
          title       = "ADX secrets only"
          description = "Secrets whose ID starts with ${local.secret_prefix}${account.writes}"
          expression  = "resource.name.startsWith(\"${local.secrets_path}${account.writes}\")"
        }
      } },
      !account.sessions ? {} : { "${name} sessions roles/storage.objectUser" = {
        account   = name
        role      = "roles/storage.objectUser"
        condition = local.sessions_condition
      } },
      account.search == null ? {} : { "${name} search ${account.search == "user" ? "roles/storage.objectUser" : "roles/storage.objectViewer"}" = {
        account   = name
        role      = account.search == "user" ? "roles/storage.objectUser" : "roles/storage.objectViewer"
        condition = local.search_condition
      } },
    )
  ]...)
}

resource "google_service_account" "runtime" {
  for_each = local.runtime_accounts

  project      = var.project_id
  account_id   = "${var.name}-${replace(each.key, "_", "-")}"
  display_name = each.value.display_name
  description  = each.value.workload ? "The installation's ${each.key} workload runs as this account. Created by dosu-gcp-bootstrap." : "Delegated read-only account for the installation's ${each.key}. Created by dosu-gcp-bootstrap."

  depends_on = [google_project_service.this]
}

resource "google_project_iam_member" "runtime" {
  for_each = local.runtime_bindings

  project = var.project_id
  role    = each.value.role
  member  = google_service_account.runtime[each.value.account].member

  dynamic "condition" {
    for_each = each.value.condition == null ? [] : [each.value.condition]
    content {
      title       = condition.value.title
      description = condition.value.description
      expression  = condition.value.expression
    }
  }
}

# The session grant's key gained "sessions" when the search bucket got its own.
# Moved, not replaced: a parallel destroy of the old key would drop the binding
# the new one shares.
moved {
  from = google_project_iam_member.runtime["seshi roles/storage.objectUser"]
  to   = google_project_iam_member.runtime["seshi sessions roles/storage.objectUser"]
}

# dosu-manager may deploy workloads that run as these accounts. This is the
# only IAM it holds on them: roles/iam.serviceAccountUser is actAs plus
# reading the account. dosu-seshi-sql is never a workload, so dosu-manager does
# not need actAs on it. On GKE a pod's account comes from its
# ServiceAccount (workload_identity in gke.tf), so dosu-manager needs none.
resource "google_service_account_iam_member" "manager_act_as" {
  for_each = { for name, sa in google_service_account.runtime : name => sa if local.runtime_accounts[name].workload && !local.gke }

  service_account_id = each.value.name
  role               = "roles/iam.serviceAccountUser"
  member             = google_service_account.manager.member
}

# dosu-seshi mints short-lived read-only tokens for dosu-seshi-sql via the IAM
# Credentials API, so DuckDB sql-worker queries hold read-only access to the
# search bucket and zero access to the session bucket or secrets.
resource "google_service_account_iam_member" "seshi_sql_token_creator" {
  service_account_id = google_service_account.runtime["seshi_sql"].name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = google_service_account.runtime["seshi"].member
}

# The first-run job sets the postgres user's password through the Cloud SQL
# Admin API, so the password exists only in Secret Manager and never in
# OpenTofu state. Nothing else: it cannot create instances or users.
resource "google_project_iam_custom_role" "database_init" {
  project     = var.project_id
  role_id     = "${local.role_prefix}DatabaseInit"
  title       = "Dosu database init"
  description = "Lets the installation's first-run job set the postgres password. Created by dosu-gcp-bootstrap."
  permissions = [
    "cloudsql.instances.get",
    "cloudsql.users.update",
  ]

  depends_on = [google_project_service.this]
}

resource "google_project_iam_member" "migrate_database_init" {
  project = var.project_id
  role    = google_project_iam_custom_role.database_init.name
  member  = google_service_account.runtime["migrate"].member
}
