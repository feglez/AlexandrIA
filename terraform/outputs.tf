output "workspace" {
  description = "Terraform workspace, which is the environment: prod or lab."
  value       = terraform.workspace
}

output "apps_namespace" {
  description = "Namespace of Nextcloud and the services."
  value       = module.network.apps_namespace
}

output "data_namespace" {
  description = "Namespace of PostgreSQL and Redis."
  value       = module.network.data_namespace
}
