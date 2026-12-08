terraform {
  required_version = "~> 1.17"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.6"
    }
  }

  # Its own state, apart from the platform's workspaces: a Secret
  # tfstate-default-operator and its Lease in the terraform-state namespace.
  backend "kubernetes" {
    secret_suffix  = "operator"
    namespace      = "terraform-state"
    config_path    = "~/.kube/config"
    config_context = "alexandria"
  }
}

provider "helm" {
  kubernetes = {
    config_path    = var.kubeconfig_path
    config_context = var.kube_context
  }
}

provider "kubernetes" {
  config_path    = var.kubeconfig_path
  config_context = var.kube_context
}
