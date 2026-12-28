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
      # The API server refuses pods that ask for more than the baseline level
      # of the Pod Security Standards allows: privileged containers, the
      # node's network or processes, folders of the node.
      "pod-security.kubernetes.io/enforce" = "baseline"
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

# --- NetworkPolicies ---------------------------------------------------------
#
# Created after the workloads of their namespace: on K3s, policies created in
# a new namespace before any pod exists can leave the pods created later
# without their rules, which then refuse the traffic they allow (K3s issue
# 15039). check-paths.sh proves the paths after each fresh apply.

resource "terraform_data" "after_data_workloads" {
  input = var.data_workloads
}

locals {
  # Ports of the data tier, and the apps pods that may use them.
  data_ports = {
    postgres = 5432
    redis    = 6379
  }
  data_clients = ["nextcloud", "nextcloud-cron", "nextcloud-webhooks", "watchman", "librarian", "observer"]
}

# Nothing goes in or out of the data namespace unless a policy allows it. Its
# pods need no DNS and no egress at all.
resource "kubernetes_network_policy_v1" "data_default_deny" {
  metadata {
    name      = "default-deny"
    namespace = kubernetes_namespace_v1.this["data"].metadata[0].name
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress", "Egress"]
  }

  depends_on = [terraform_data.after_data_workloads]
}

# PostgreSQL and Redis accept connections only from the apps pods that use
# them.
resource "kubernetes_network_policy_v1" "data" {
  for_each = local.data_ports

  metadata {
    name      = each.key
    namespace = kubernetes_namespace_v1.this["data"].metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = {
        "app.kubernetes.io/name" = each.key
      }
    }
    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = kubernetes_namespace_v1.this["apps"].metadata[0].name
          }
        }
        pod_selector {
          match_expressions {
            key      = "app.kubernetes.io/name"
            operator = "In"
            values   = local.data_clients
          }
        }
      }
      ports {
        port     = each.value
        protocol = "TCP"
      }
    }
  }

  depends_on = [terraform_data.after_data_workloads]
}

# --- NetworkPolicies of the apps namespace -----------------------------------

resource "terraform_data" "after_apps_workloads" {
  input = var.apps_workloads
}

locals {
  apps_workloads = concat(
    ["nextcloud", "nextcloud-cron", "nextcloud-webhooks", "bootstrap", "watchman", "librarian", "observer"],
    var.llm ? ["ollama", "ollama-pull"] : [],
  )

  # Connections inside the apps namespace: the pods in "from" may open "port"
  # on the "to" pods. Each one is an ingress rule in the policy of "to" and an
  # egress rule in the policy of each pod in "from".
  apps_paths = concat(
    [
      { to = "nextcloud", port = 80, from = ["watchman", "librarian", "observer", "bootstrap"] },
      # Nextcloud's webhook calls, sent by the worker, or by cron if the
      # worker is down.
      { to = "watchman", port = 8001, from = ["nextcloud-cron", "nextcloud-webhooks"] },
      # The quota check.
      { to = "observer", port = 8001, from = ["watchman"] },
    ],
    var.llm ? [{ to = "ollama", port = 11434, from = ["librarian", "ollama-pull"] }] : [],
  )

  # The model download: HTTPS to the Internet, never to the home network,
  # the cluster or the tailnet.
  internet_except = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "169.254.0.0/16"]
}

# Nothing goes in or out of the apps namespace unless a policy allows it.
resource "kubernetes_network_policy_v1" "apps_default_deny" {
  metadata {
    name      = "default-deny"
    namespace = kubernetes_namespace_v1.this["apps"].metadata[0].name
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress", "Egress"]
  }

  depends_on = [terraform_data.after_apps_workloads]
}

# Every apps pod may ask the cluster's DNS for the addresses of the Services.
resource "kubernetes_network_policy_v1" "apps_allow_dns" {
  metadata {
    name      = "allow-dns"
    namespace = kubernetes_namespace_v1.this["apps"].metadata[0].name
  }

  spec {
    pod_selector {}
    policy_types = ["Egress"]

    egress {
      to {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "kube-system"
          }
        }
        pod_selector {
          match_labels = {
            "k8s-app" = "kube-dns"
          }
        }
      }
      ports {
        port     = 53
        protocol = "UDP"
      }
      ports {
        port     = 53
        protocol = "TCP"
      }
    }
  }

  depends_on = [terraform_data.after_apps_workloads]
}

# One policy per workload, with exactly the connections it needs.
resource "kubernetes_network_policy_v1" "apps" {
  for_each = toset(local.apps_workloads)

  metadata {
    name      = each.key
    namespace = kubernetes_namespace_v1.this["apps"].metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = {
        "app.kubernetes.io/name" = each.key
      }
    }
    policy_types = ["Ingress", "Egress"]

    dynamic "ingress" {
      for_each = [for path in local.apps_paths : path if path.to == each.key]
      content {
        from {
          pod_selector {
            match_expressions {
              key      = "app.kubernetes.io/name"
              operator = "In"
              values   = ingress.value.from
            }
          }
        }
        ports {
          port     = ingress.value.port
          protocol = "TCP"
        }
      }
    }

    # The ingress proxies, which the operator runs in its own namespace, reach
    # the web interface and the public APIs, never the internal ports.
    dynamic "ingress" {
      for_each = contains(keys(var.public_services), each.key) ? [var.public_services[each.key]] : []
      content {
        from {
          namespace_selector {
            match_labels = {
              "kubernetes.io/metadata.name" = local.proxy_namespace
            }
          }
        }
        ports {
          port     = ingress.value
          protocol = "TCP"
        }
      }
    }

    dynamic "egress" {
      for_each = [for path in local.apps_paths : path if contains(path.from, each.key)]
      content {
        to {
          pod_selector {
            match_labels = {
              "app.kubernetes.io/name" = egress.value.to
            }
          }
        }
        ports {
          port     = egress.value.port
          protocol = "TCP"
        }
      }
    }

    # PostgreSQL and Redis, in the data namespace.
    dynamic "egress" {
      for_each = contains(local.data_clients, each.key) ? local.data_ports : {}
      content {
        to {
          namespace_selector {
            match_labels = {
              "kubernetes.io/metadata.name" = kubernetes_namespace_v1.this["data"].metadata[0].name
            }
          }
          pod_selector {
            match_labels = {
              "app.kubernetes.io/name" = egress.key
            }
          }
        }
        ports {
          port     = egress.value
          protocol = "TCP"
        }
      }
    }

    dynamic "egress" {
      for_each = each.key == "ollama" ? [443] : []
      content {
        to {
          ip_block {
            cidr   = "0.0.0.0/0"
            except = local.internet_except
          }
        }
        ports {
          port     = egress.value
          protocol = "TCP"
        }
      }
    }
  }

  depends_on = [terraform_data.after_apps_workloads]
}

# --- Ingress -----------------------------------------------------------------
#
# The Tailscale operator (terraform/operator) runs a proxy for the Ingress in
# its own namespace. The proxy joins the tailnet as a device named after the
# environment's hostname, gets an HTTPS certificate for
# https://<hostname>.<tailnet>.ts.net, and sends each path to its Service.

locals {
  proxy_namespace = "tailscale"

  # Path prefix and the Service that serves it (README section 4.1).
  ingress_paths = {
    "/"                   = "nextcloud"
    "/api/v1/submissions" = "watchman"
    "/api/v1/collections" = "watchman"
    "/api/v1/policies"    = "watchman"
    "/api/v1/search"      = "librarian"
    "/api/v1/questions"   = "librarian"
    "/api/v1/documents"   = "librarian"
    "/api/v1/reindex"     = "librarian"
    "/api/v1/usage"       = "observer"
    "/api/v1/quotas"      = "observer"
    "/api/v1/reports"     = "observer"
  }

  # Let's Encrypt allows 5 duplicate certificates a week, which a lab applied
  # and destroyed often would reach, so the lab's certificates come from its
  # staging environment. The field is written only when it is true: right
  # after creating a ProxyClass, the operator rewrites it and drops the fields
  # that are false, which would show as a change in every plan. Without it,
  # the certificates come from the production environment.
  staging_certificates = {
    for field, value in { useLetsEncryptStagingEnvironment = true } :
    field => value if var.lets_encrypt_staging
  }
}

# Settings of the environment's proxy: requests and limits, no logs sent to
# Tailscale and no port asked of the home router (as for the operator), and
# where its certificate comes from.
resource "kubernetes_manifest" "proxy_class" {
  manifest = {
    apiVersion = "tailscale.com/v1alpha1"
    kind       = "ProxyClass"
    metadata = {
      name = var.hostname
      labels = {
        "app.kubernetes.io/part-of" = "alexandria"
      }
    }
    spec = merge(local.staging_certificates, {
      statefulSet = {
        pod = {
          tailscaleContainer = {
            env = [
              { name = "TS_NO_LOGS_NO_SUPPORT", value = "true" },
              { name = "TS_DISABLE_PORTMAPPER", value = "true" },
            ]
            resources = {
              requests = {
                cpu    = "20m"
                memory = "48Mi"
              }
              limits = {
                cpu    = "500m"
                memory = "256Mi"
              }
            }
          }
        }
      }
    })
  }
}

resource "kubernetes_ingress_v1" "this" {
  metadata {
    name      = "alexandria"
    namespace = kubernetes_namespace_v1.this["apps"].metadata[0].name
    labels = {
      "app.kubernetes.io/part-of" = "alexandria"
      "tailscale.com/proxy-class" = kubernetes_manifest.proxy_class.manifest.metadata.name
    }
    # Written only while Funnel is on. The proxy then answers the Internet
    # too, on the same address.
    annotations = { for key, value in { "tailscale.com/funnel" = "true" } : key => value if var.funnel }
  }

  spec {
    ingress_class_name = "tailscale"

    # HTTPS only, on port 443, for the devices of the tailnet (and for the
    # Internet while Funnel is on).
    tls {
      hosts = [var.hostname]
    }

    rule {
      http {
        dynamic "path" {
          for_each = local.ingress_paths
          content {
            path      = path.key
            path_type = "Prefix"
            backend {
              service {
                name = path.value
                port {
                  number = var.public_services[path.value]
                }
              }
            }
          }
        }
      }
    }
  }

  # Created once its proxy is on the tailnet. Deleting it waits for the
  # operator to remove the proxy and its device.
  wait_for_load_balancer = true
  timeouts {
    create = "10m"
    delete = "10m"
  }

  # After the namespace's NetworkPolicies, which let the proxy in.
  depends_on = [kubernetes_network_policy_v1.apps]
}
