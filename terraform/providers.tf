terraform {
  required_version = "~> 1.17"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.6"
    }
  }

  # The state lives in the cluster itself: one Secret per workspace
  # (tfstate-<workspace>-alexandria) and a Lease beside it as the lock. The
  # terraform-state namespace is made by hand and never managed here.
  backend "kubernetes" {
    secret_suffix  = "alexandria"
    namespace      = "terraform-state"
    config_path    = "~/.kube/config"
    config_context = "alexandria"
  }
}

provider "kubernetes" {
  config_path    = var.kubeconfig_path
  config_context = var.kube_context
}
