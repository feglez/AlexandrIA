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
