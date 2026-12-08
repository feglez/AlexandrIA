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
