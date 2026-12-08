locals {
  # One Terraform workspace per environment, each with its own state. lab is
  # a copy of the platform in its own namespaces, applied to try a change and
  # destroyed afterwards.
  environments = {
    prod = {
      apps_namespace = "alexandria"
      data_namespace = "alexandria-data"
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
      protect        = false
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
}
