variable "apps_namespace" {
  description = "Namespace of Nextcloud and the services."
  type        = string
}

variable "data_namespace" {
  description = "Namespace of PostgreSQL and Redis."
  type        = string
}

variable "quotas" {
  description = "ResourceQuota of each namespace (keys apps and data)."
  type = map(object({
    requests_cpu    = string
    requests_memory = string
    limits_cpu      = string
    limits_memory   = string
  }))
}

variable "data_workloads" {
  description = "Ids of the data namespace's workloads, created before its NetworkPolicies."
  type        = list(string)
}

variable "apps_workloads" {
  description = "Ids of the apps namespace's workloads, created before its NetworkPolicies."
  type        = list(string)
}

variable "llm" {
  description = "Whether the environment runs the language model, whose pods get their own policies."
  type        = bool
}

variable "hostname" {
  description = "Device name of the environment's ingress on the tailnet, which is also the name of its ProxyClass."
  type        = string
}

variable "lets_encrypt_staging" {
  description = "Whether the ingress gets its certificate from Let's Encrypt's staging environment, which browsers don't trust."
  type        = bool
}

variable "funnel" {
  description = "Whether Tailscale Funnel opens the ingress to the Internet."
  type        = bool
}

variable "public_services" {
  description = "Port of the web interface or public API of each Service that the ingress routes to, by name (the name of its workload)."
  type        = map(number)
}
