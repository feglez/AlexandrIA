output "namespace" {
  description = "Namespace of the operator and of the ingress proxies it runs."
  value       = helm_release.tailscale_operator.namespace
}

output "chart_version" {
  description = "Version of the installed chart."
  value       = helm_release.tailscale_operator.version
}

output "ingress_class" {
  description = "IngressClass that the platform's Ingresses name."
  value       = local.ingress_class
}
