output "workloads" {
  description = "Ids of the Deployments and Jobs, so the namespace's NetworkPolicies can be created after them."
  value = concat(
    [
      kubernetes_deployment_v1.nextcloud.id,
      kubernetes_deployment_v1.nextcloud_cron.id,
      kubernetes_deployment_v1.nextcloud_webhooks.id,
      kubernetes_job_v1.bootstrap.id,
      kubernetes_deployment_v1.watchman.id,
      kubernetes_deployment_v1.librarian.id,
      kubernetes_deployment_v1.observer.id,
    ],
    kubernetes_deployment_v1.ollama[*].id,
    kubernetes_job_v1.ollama_pull[*].id,
  )
}

output "nextcloud_address" {
  description = "Nextcloud's address inside the cluster."
  value       = "${kubernetes_service_v1.nextcloud.metadata[0].name}.${var.namespace}.svc.cluster.local:80"
}

output "service_addresses" {
  description = "Address of each service's public API inside the cluster."
  value = {
    for service in [kubernetes_service_v1.watchman, kubernetes_service_v1.librarian, kubernetes_service_v1.observer] :
    service.metadata[0].name => "${service.metadata[0].name}.${var.namespace}.svc.cluster.local:8000"
  }
}
