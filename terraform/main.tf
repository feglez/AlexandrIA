locals {
  # One Terraform workspace per environment, each with its own state. lab is
  # a copy of the platform in its own namespaces, applied to try a change and
  # destroyed afterwards.
  environments = {
    prod = {
      apps_namespace = "alexandria"
      data_namespace = "alexandria-data"
      # Runs Ollama and downloads its model.
      llm = true
      # Adds the guard below.
      protect = true
      quotas = {
        apps = { requests_cpu = "1", requests_memory = "2304Mi", limits_cpu = "8", limits_memory = "9Gi" }
        data = { requests_cpu = "200m", requests_memory = "256Mi", limits_cpu = "2", limits_memory = "1Gi" }
      }
    }
    lab = {
      apps_namespace = "alexandria-lab"
      data_namespace = "alexandria-lab-data"
      # Without the language model the questions fail, as in CI.
      llm     = false
      protect = false
      quotas = {
        apps = { requests_cpu = "600m", requests_memory = "1280Mi", limits_cpu = "5", limits_memory = "5Gi" }
        data = { requests_cpu = "200m", requests_memory = "256Mi", limits_cpu = "2", limits_memory = "1Gi" }
      }
    }
  }

  # Fails with "Invalid index" in any other workspace, "default" included, so
  # nothing is ever applied outside prod and lab.
  env = local.environments[terraform.workspace]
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
  # The NetworkPolicies of each namespace come after its workloads.
  data_workloads = module.persistence.workloads
}

# Kubernetes Secrets of the data tier, built from var.secrets. They and the
# rest of what Terraform writes into the cluster are kept in its state.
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
