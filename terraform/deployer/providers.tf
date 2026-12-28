terraform {
  required_version = "~> 1.17"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.6"
    }
  }

  # Its own state, which the account can't write: a Secret
  # tfstate-default-deployer and its Lease in the terraform-state namespace.
  backend "kubernetes" {
    secret_suffix  = "deployer"
    namespace      = "terraform-state"
    config_path    = "~/.kube/config"
    config_context = "alexandria"
  }
}

provider "kubernetes" {
  config_path    = var.kubeconfig_path
  config_context = var.kube_context
}
