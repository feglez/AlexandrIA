# Both namespaces are handed out only once their LimitRange and quota exist,
# so no pod is ever created without them.

output "apps_namespace" {
  description = "Namespace of Nextcloud and the services."
  value       = kubernetes_namespace_v1.this["apps"].metadata[0].name
  depends_on  = [kubernetes_limit_range_v1.this, kubernetes_resource_quota_v1.this]
}

output "data_namespace" {
  description = "Namespace of PostgreSQL and Redis."
  value       = kubernetes_namespace_v1.this["data"].metadata[0].name
  depends_on  = [kubernetes_limit_range_v1.this, kubernetes_resource_quota_v1.this]
}

output "ingress_hostname" {
  description = "Device name of the environment's ingress on the tailnet."
  value       = kubernetes_ingress_v1.this.spec[0].tls[0].hosts[0]
}
