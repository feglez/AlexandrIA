variable "kubeconfig_path" {
  description = "Path of the kubeconfig file that reaches the cluster. It is never committed."
  type        = string
  default     = "~/.kube/config"
}

variable "kube_context" {
  description = "Context of the kubeconfig file to use."
  type        = string
  default     = "alexandria"
}

variable "chart_version" {
  description = "Version of the tailscale-operator Helm chart, which is also the version of the operator and of its proxies."
  type        = string
  default     = "1.106.4"
}
