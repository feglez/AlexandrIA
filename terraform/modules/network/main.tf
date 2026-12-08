terraform {
  required_providers {
    kubernetes = {
      source = "hashicorp/kubernetes"
    }
  }
}

locals {
  # The apps namespace plays the part of a public subnet and the data
  # namespace that of a private one, which only the apps can reach.
  namespaces = {
    apps = var.apps_namespace
    data = var.data_namespace
  }

  # Largest container allowed in each namespace.
  max_container = {
    apps = { cpu = "2", memory = "3Gi" }
    data = { cpu = "1", memory = "1Gi" }
  }
}

resource "kubernetes_namespace_v1" "this" {
  for_each = local.namespaces

  metadata {
    name = each.value
    labels = {
      "app.kubernetes.io/part-of" = "alexandria"
    }
  }

  # Pods can't be created before the namespace's default service account.
  wait_for_default_service_account = true
}

# Requests and limits for any container that sets none (the probe pods of
# check-paths.sh), and the largest container allowed.
resource "kubernetes_limit_range_v1" "this" {
  for_each = local.namespaces

  metadata {
    name      = "limits"
    namespace = kubernetes_namespace_v1.this[each.key].metadata[0].name
  }

  spec {
    limit {
      type = "Container"
      default = {
        cpu    = "100m"
        memory = "64Mi"
      }
      default_request = {
        cpu    = "10m"
        memory = "16Mi"
      }
      max = local.max_container[each.key]
    }
  }
}

# What the namespace's pods may reserve together. The requests of all the
# namespaces add up to less than the node's allocatable, so every pod can be
# scheduled; the limits may add up to more.
resource "kubernetes_resource_quota_v1" "this" {
  for_each = local.namespaces

  metadata {
    name      = "quota"
    namespace = kubernetes_namespace_v1.this[each.key].metadata[0].name
  }

  spec {
    hard = {
      "requests.cpu"    = var.quotas[each.key].requests_cpu
      "requests.memory" = var.quotas[each.key].requests_memory
      "limits.cpu"      = var.quotas[each.key].limits_cpu
      "limits.memory"   = var.quotas[each.key].limits_memory
    }
  }
}
