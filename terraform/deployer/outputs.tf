output "service_account" {
  description = "Name of the deployer's ServiceAccount."
  value       = kubernetes_service_account_v1.deployer.metadata[0].name
}

output "namespace" {
  description = "Namespace of the deployer's ServiceAccount."
  value       = kubernetes_service_account_v1.deployer.metadata[0].namespace
}
