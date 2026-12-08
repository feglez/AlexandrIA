terraform {
  required_providers {
    kubernetes = {
      source = "hashicorp/kubernetes"
    }
  }
}

locals {
  # Same images as in compose.yaml.
  images = {
    postgres = "pgvector/pgvector:0.8.7-pg17-trixie"
    redis    = "redis:8.8.4-alpine"
  }

  # Services select both labels; NetworkPolicies select only the name, so the
  # probe pods of check-paths.sh get a workload's policies without becoming
  # endpoints of its Service.
  labels = {
    for name in ["postgres", "redis"] : name => {
      "app.kubernetes.io/name"    = name
      "app.kubernetes.io/part-of" = "alexandria"
    }
  }

  # Every volume of the platform, with its namespace and size. The data
  # tier's are used here; Nextcloud's and the language model's by the compute
  # module.
  volumes = merge(
    {
      postgres-data  = { namespace = var.data_namespace, size = "10Gi" }
      redis-data     = { namespace = var.data_namespace, size = "1Gi" }
      nextcloud-html = { namespace = var.apps_namespace, size = "5Gi" }
      nextcloud-data = { namespace = var.apps_namespace, size = "50Gi" }
    },
    var.llm ? { ollama-models = { namespace = var.apps_namespace, size = "10Gi" } } : {},
  )
}

# --- Secrets and configuration -----------------------------------------------

# The superuser's password and those of the four databases, which
# 01-databases.sh reads.
resource "kubernetes_secret_v1" "postgres" {
  metadata {
    name      = "postgres"
    namespace = var.data_namespace
  }

  data = var.postgres_secret
}

resource "kubernetes_secret_v1" "redis" {
  metadata {
    name      = "redis"
    namespace = var.data_namespace
  }

  data = var.redis_secret
}

# compose's init script, which creates one role and one database per
# component, the first time the data volume is empty.
resource "kubernetes_config_map_v1" "postgres_initdb" {
  metadata {
    name      = "postgres-initdb"
    namespace = var.data_namespace
  }

  data = {
    "01-databases.sh" = var.postgres_init_script
  }
}

# --- Volumes -----------------------------------------------------------------

resource "kubernetes_persistent_volume_claim_v1" "this" {
  for_each = local.volumes

  metadata {
    name      = each.key
    namespace = each.value.namespace
    labels = {
      "app.kubernetes.io/part-of" = "alexandria"
    }
  }

  spec {
    access_modes       = ["ReadWriteOnce"]
    storage_class_name = "local-path"
    resources {
      requests = {
        storage = each.value.size
      }
    }
  }

  # local-path binds a volume only when the first pod uses it.
  wait_until_bound = false
}

# --- PostgreSQL --------------------------------------------------------------

resource "kubernetes_deployment_v1" "postgres" {
  metadata {
    name      = "postgres"
    namespace = var.data_namespace
    labels    = local.labels.postgres
  }

  spec {
    # Written so that "kubectl scale" shows up as drift.
    replicas = 1

    selector {
      match_labels = local.labels.postgres
    }

    # Two pods must never share the data directory.
    strategy {
      type = "Recreate"
    }

    template {
      metadata {
        labels = local.labels.postgres
      }

      spec {
        automount_service_account_token = false
        enable_service_links            = false

        container {
          name  = "postgres"
          image = local.images.postgres

          env_from {
            secret_ref {
              name = kubernetes_secret_v1.postgres.metadata[0].name
            }
          }

          port {
            name           = "postgres"
            container_port = 5432
          }

          volume_mount {
            name       = "data"
            mount_path = "/var/lib/postgresql/data"
          }

          volume_mount {
            name       = "initdb"
            mount_path = "/docker-entrypoint-initdb.d/01-databases.sh"
            sub_path   = "01-databases.sh"
            read_only  = true
          }

          # Over TCP: during the first start the init script runs on a
          # temporary server that only listens on the Unix socket.
          readiness_probe {
            exec {
              command = ["pg_isready", "--host=127.0.0.1", "--username=postgres"]
            }
            period_seconds  = 10
            timeout_seconds = 5
          }

          resources {
            requests = {
              cpu    = "100m"
              memory = "192Mi"
            }
            limits = {
              cpu    = "1"
              memory = "768Mi"
            }
          }
        }

        volume {
          name = "data"
          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.this["postgres-data"].metadata[0].name
          }
        }

        volume {
          name = "initdb"
          config_map {
            name         = kubernetes_config_map_v1.postgres_initdb.metadata[0].name
            default_mode = "0755"
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "postgres" {
  metadata {
    name      = "postgres"
    namespace = var.data_namespace
    labels    = local.labels.postgres
  }

  spec {
    type     = "ClusterIP"
    selector = local.labels.postgres

    port {
      name        = "postgres"
      port        = 5432
      target_port = "postgres"
    }
  }
}

# --- Redis -------------------------------------------------------------------

resource "kubernetes_deployment_v1" "redis" {
  metadata {
    name      = "redis"
    namespace = var.data_namespace
    labels    = local.labels.redis
  }

  spec {
    replicas = 1

    selector {
      match_labels = local.labels.redis
    }

    strategy {
      type = "Recreate"
    }

    template {
      metadata {
        labels = local.labels.redis
      }

      spec {
        automount_service_account_token = false
        enable_service_links            = false

        container {
          name  = "redis"
          image = local.images.redis
          # Append-only file so the event stream survives restarts. Kubernetes
          # replaces $(REDIS_PASSWORD) with the variable below.
          args = ["--appendonly", "yes", "--requirepass", "$(REDIS_PASSWORD)"]

          env {
            name = "REDIS_PASSWORD"
            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.redis.metadata[0].name
                key  = "REDIS_PASSWORD"
              }
            }
          }

          # redis-cli reads the password from here (readiness probe).
          env {
            name = "REDISCLI_AUTH"
            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.redis.metadata[0].name
                key  = "REDIS_PASSWORD"
              }
            }
          }

          port {
            name           = "redis"
            container_port = 6379
          }

          volume_mount {
            name       = "data"
            mount_path = "/data"
          }

          readiness_probe {
            exec {
              command = ["sh", "-c", "redis-cli ping | grep -q PONG"]
            }
            period_seconds  = 10
            timeout_seconds = 5
          }

          resources {
            requests = {
              cpu    = "25m"
              memory = "32Mi"
            }
            limits = {
              cpu    = "250m"
              memory = "192Mi"
            }
          }
        }

        volume {
          name = "data"
          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.this["redis-data"].metadata[0].name
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "redis" {
  metadata {
    name      = "redis"
    namespace = var.data_namespace
    labels    = local.labels.redis
  }

  spec {
    type     = "ClusterIP"
    selector = local.labels.redis

    port {
      name        = "redis"
      port        = 6379
      target_port = "redis"
    }
  }
}
