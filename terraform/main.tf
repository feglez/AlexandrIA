locals {
  # One Terraform workspace per environment, each with its own state. lab is
  # a copy of the platform in its own namespaces, applied to try a change and
  # destroyed afterwards.
  environments = {
    prod = {
      apps_namespace = "alexandria"
      data_namespace = "alexandria-data"
      # Device name of the ingress on the tailnet, and name of its
      # ProxyClass: the environment's address is
      # https://<hostname>.<tailnet_domain>.
      hostname = "alexandria"
      # Certificate from Let's Encrypt's production environment.
      lets_encrypt_staging = false
      # Off unless the variable turns it on.
      funnel = var.funnel
      # Runs Ollama and downloads its model.
      llm = true
      # Adds the guard below.
      protect = true
      # The apps quota has room for the extra pod of a rolling update.
      quotas = {
        apps = { requests_cpu = "1100m", requests_memory = "2240Mi", limits_cpu = "8", limits_memory = "9Gi" }
        data = { requests_cpu = "200m", requests_memory = "256Mi", limits_cpu = "2", limits_memory = "1Gi" }
      }
    }
    lab = {
      apps_namespace = "alexandria-lab"
      data_namespace = "alexandria-lab-data"
      hostname       = "alexandria-lab"
      # Applied and destroyed often: its certificates come from Let's
      # Encrypt's staging environment, which browsers don't trust.
      lets_encrypt_staging = true
      # Never open to the Internet.
      funnel = false
      # Without the language model the questions fail, as in CI.
      llm     = false
      protect = false
      quotas = {
        apps = { requests_cpu = "800m", requests_memory = "1600Mi", limits_cpu = "6", limits_memory = "6Gi" }
        data = { requests_cpu = "200m", requests_memory = "256Mi", limits_cpu = "2", limits_memory = "1Gi" }
      }
    }
  }

  # Fails with "Invalid index" in any other workspace, "default" included, so
  # nothing is ever applied outside prod and lab.
  env = local.environments[terraform.workspace]

  # Known before the ingress exists, so Nextcloud is installed with it as a
  # trusted domain.
  public_host = "${local.env.hostname}.${var.tailnet_domain}"
}

# Guard: prod can't be destroyed. "terraform destroy" (or "plan -destroy")
# in prod stops with "Instance cannot be destroyed" before deleting anything.
resource "terraform_data" "keep_prod" {
  count = local.env.protect ? 1 : 0

  lifecycle {
    prevent_destroy = true
  }
}

module "network" {
  source = "./modules/network"

  apps_namespace = local.env.apps_namespace
  data_namespace = local.env.data_namespace
  quotas         = local.env.quotas
  llm            = local.env.llm
  # The NetworkPolicies of each namespace come after its workloads.
  data_workloads = module.persistence.workloads
  apps_workloads = module.compute.workloads
  # The ingress.
  hostname             = local.env.hostname
  lets_encrypt_staging = local.env.lets_encrypt_staging
  funnel               = local.env.funnel
  public_services      = module.compute.public_services
}

# Kubernetes Secrets, built from var.secrets. They and the rest of what
# Terraform writes into the cluster are kept in its state.
locals {
  postgres_secret = {
    POSTGRES_PASSWORD     = var.secrets.postgres_password
    NEXTCLOUD_DB_PASSWORD = var.secrets.nextcloud_db_password
    WATCHMAN_DB_PASSWORD  = var.secrets.watchman_db_password
    LIBRARIAN_DB_PASSWORD = var.secrets.librarian_db_password
    OBSERVER_DB_PASSWORD  = var.secrets.observer_db_password
  }
  redis_secret = {
    REDIS_PASSWORD = var.secrets.redis_password
  }
}

module "persistence" {
  source = "./modules/persistence"

  data_namespace  = module.network.data_namespace
  apps_namespace  = module.network.apps_namespace
  llm             = local.env.llm
  postgres_secret = local.postgres_secret
  redis_secret    = local.redis_secret
  # The same script as in compose, never a copy.
  postgres_init_script = file("${path.module}/../compose/postgres/initdb/01-databases.sh")
}

# Secrets of the apps namespace (README section 10.5), one per pod that needs
# one. The database and Redis addresses are those of the data tier, and the
# URLs are the same as in compose.
locals {
  postgres_address = "${module.persistence.postgres_host}:5432"
  redis_url        = "redis://:${var.secrets.redis_password}@${module.persistence.redis_host}:6379/1"

  apps_secrets = {
    nextcloud = {
      POSTGRES_PASSWORD           = var.secrets.nextcloud_db_password
      NEXTCLOUD_ADMIN_PASSWORD    = var.secrets.nextcloud_admin_password
      REDIS_HOST_PASSWORD         = var.secrets.redis_password
      ALEXANDRIA_SERVICE_PASSWORD = var.secrets.alexandria_service_password
      OBSERVER_ACCOUNT_PASSWORD   = var.secrets.observer_account_password
      DEMO_ALICE_PASSWORD         = var.secrets.demo_alice_password
      DEMO_BOB_PASSWORD           = var.secrets.demo_bob_password
      DEMO_CAROL_PASSWORD         = var.secrets.demo_carol_password
    }
    bootstrap = {
      NEXTCLOUD_ADMIN_PASSWORD   = var.secrets.nextcloud_admin_password
      NEXTCLOUD_SERVICE_PASSWORD = var.secrets.alexandria_service_password
      WEBHOOK_SECRET             = var.secrets.webhook_secret
    }
    watchman = {
      DATABASE_URL               = "postgresql+asyncpg://watchman:${var.secrets.watchman_db_password}@${local.postgres_address}/watchman"
      REDIS_URL                  = local.redis_url
      NEXTCLOUD_SERVICE_PASSWORD = var.secrets.alexandria_service_password
      OBSERVER_INTERNAL_TOKEN    = var.secrets.observer_internal_token
      WEBHOOK_SECRET             = var.secrets.webhook_secret
    }
    librarian = {
      DATABASE_URL               = "postgresql+asyncpg://librarian:${var.secrets.librarian_db_password}@${local.postgres_address}/librarian"
      REDIS_URL                  = local.redis_url
      NEXTCLOUD_SERVICE_PASSWORD = var.secrets.alexandria_service_password
    }
    observer = {
      DATABASE_URL                = "postgresql+asyncpg://observer:${var.secrets.observer_db_password}@${local.postgres_address}/observer"
      REDIS_URL                   = local.redis_url
      NEXTCLOUD_OBSERVER_PASSWORD = var.secrets.observer_account_password
      OBSERVER_INTERNAL_TOKEN     = var.secrets.observer_internal_token
    }
  }
}

module "compute" {
  source = "./modules/compute"

  namespace     = module.network.apps_namespace
  llm           = local.env.llm
  image_tag     = var.image_tag
  public_host   = local.public_host
  postgres_host = module.persistence.postgres_host
  redis_host    = module.persistence.redis_host
  secrets       = local.apps_secrets
  volume_claims = module.persistence.volume_claims
  # The same hook as in compose, never a copy.
  nextcloud_hook_script = file("${path.module}/../compose/nextcloud/hooks/post-installation/10-alexandria.sh")
  nextcloud_admin_user  = var.nextcloud_admin_user
  library_collections   = var.library_collections
  monthly_cost_eur      = var.monthly_cost_eur
  ollama_model          = var.ollama_model
}
