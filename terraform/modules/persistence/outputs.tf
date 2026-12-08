output "workloads" {
  description = "Ids of the Deployments, so the namespace's NetworkPolicies can be created after them."
  value       = [kubernetes_deployment_v1.postgres.id, kubernetes_deployment_v1.redis.id]
}

output "persistent_volume_claims" {
  description = "Name of each PersistentVolumeClaim and its namespace."
  value       = { for pvc in kubernetes_persistent_volume_claim_v1.this : pvc.metadata[0].name => pvc.metadata[0].namespace }
}

output "volume_claims" {
  description = "Name of the PersistentVolumeClaim of each volume, for the pods that mount them."
  value       = { for key, pvc in kubernetes_persistent_volume_claim_v1.this : key => pvc.metadata[0].name }
}

output "postgres_address" {
  description = "PostgreSQL's address inside the cluster."
  value       = "${kubernetes_service_v1.postgres.metadata[0].name}.${var.data_namespace}.svc.cluster.local:5432"
}

output "redis_address" {
  description = "Redis's address inside the cluster."
  value       = "${kubernetes_service_v1.redis.metadata[0].name}.${var.data_namespace}.svc.cluster.local:6379"
}

# The host names are handed out only once the Deployment is ready, so
# whatever uses them (Nextcloud and the services' Secrets) starts after it.

output "postgres_host" {
  description = "PostgreSQL's host name inside the cluster, once it is ready."
  value       = "${kubernetes_service_v1.postgres.metadata[0].name}.${var.data_namespace}.svc.cluster.local"
  depends_on  = [kubernetes_deployment_v1.postgres]
}

output "redis_host" {
  description = "Redis's host name inside the cluster, once it is ready."
  value       = "${kubernetes_service_v1.redis.metadata[0].name}.${var.data_namespace}.svc.cluster.local"
  depends_on  = [kubernetes_deployment_v1.redis]
}
