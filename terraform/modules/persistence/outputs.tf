output "workloads" {
  description = "Ids of the Deployments, so the namespace's NetworkPolicies can be created after them."
  value       = [kubernetes_deployment_v1.postgres.id, kubernetes_deployment_v1.redis.id]
}

output "persistent_volume_claims" {
  description = "Name of each PersistentVolumeClaim and its namespace."
  value       = { for pvc in kubernetes_persistent_volume_claim_v1.this : pvc.metadata[0].name => pvc.metadata[0].namespace }
}

output "postgres_address" {
  description = "PostgreSQL's address inside the cluster."
  value       = "${kubernetes_service_v1.postgres.metadata[0].name}.${var.namespace}.svc.cluster.local:5432"
}

output "redis_address" {
  description = "Redis's address inside the cluster."
  value       = "${kubernetes_service_v1.redis.metadata[0].name}.${var.namespace}.svc.cluster.local:6379"
}
