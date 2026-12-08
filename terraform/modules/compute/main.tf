terraform {
  required_providers {
    kubernetes = {
      source = "hashicorp/kubernetes"
    }
  }
}

locals {
  # Same images as in compose.yaml. CI publishes ours for amd64 and arm64.
  images = {
    nextcloud = "nextcloud:35.0.3-apache"
    ollama    = "ollama/ollama:0.40.16"
    watchman  = "ghcr.io/feglez/alexandria-watchman:${var.image_tag}"
    librarian = "ghcr.io/feglez/alexandria-librarian:${var.image_tag}"
    observer  = "ghcr.io/feglez/alexandria-observer:${var.image_tag}"
  }

  # Services select both labels; NetworkPolicies select only the name, so the
  # probe pods of check-paths.sh get a workload's policies without becoming
  # endpoints of its Service.
  labels = {
    for name in [
      "nextcloud", "nextcloud-cron", "nextcloud-webhooks", "bootstrap",
      "watchman", "librarian", "observer", "ollama", "ollama-pull",
    ] :
    name => {
      "app.kubernetes.io/name"    = name
      "app.kubernetes.io/part-of" = "alexandria"
    }
  }

  # Base of the links to Nextcloud and of the problem type URIs in the
  # services' answers: the address of the environment's ingress.
  public_base_url = "https://${var.public_host}"

  # Ollama's CPU limit, which is also the number of threads librarian asks it
  # to use for an answer.
  ollama_cpus = 2
}

# Secrets of the apps namespace, built by the root module from var.secrets.
# Each pod reads only its own.
resource "kubernetes_secret_v1" "this" {
  for_each = toset(["nextcloud", "bootstrap", "watchman", "librarian", "observer"])

  metadata {
    name      = each.key
    namespace = var.namespace
  }

  data = var.secrets[each.key]
}
