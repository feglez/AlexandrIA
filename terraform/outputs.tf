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

output "persistent_volume_claims" {
  description = "Name of each PersistentVolumeClaim and its namespace."
  value       = module.persistence.persistent_volume_claims
}

output "postgres_address" {
  description = "PostgreSQL's address inside the cluster."
  value       = module.persistence.postgres_address
}

output "redis_address" {
  description = "Redis's address inside the cluster."
  value       = module.persistence.redis_address
}

output "nextcloud_address" {
  description = "Nextcloud's address inside the cluster."
  value       = module.compute.nextcloud_address
}

output "service_addresses" {
  description = "Address of each service's public API inside the cluster."
  value       = module.compute.service_addresses
}

output "ingress_hostname" {
  description = "Device name of the environment's ingress on the tailnet."
  value       = module.network.ingress_hostname
}

output "url" {
  description = "Address of the environment, https://<ingress_hostname>.<tailnet_domain>. Sensitive because it holds the tailnet's name: read it with terraform output -raw url."
  value       = "https://${local.public_host}"
  sensitive   = true
}
