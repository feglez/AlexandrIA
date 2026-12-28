# --- bootstrap ---------------------------------------------------------------

# One-shot job, once Nextcloud is installed: creates the library folders, the
# share with the members and the sub-admin rights, and registers watchman's
# webhook. It runs when the Job is created; it checks what already exists, so
# running it again is safe.
resource "kubernetes_job_v1" "bootstrap" {
  metadata {
    name      = "bootstrap"
    namespace = var.namespace
    labels    = local.labels.bootstrap
  }

  spec {
    backoff_limit = 6

    template {
      metadata {
        labels = local.labels.bootstrap
      }

      spec {
        restart_policy                  = "Never"
        automount_service_account_token = false
        enable_service_links            = false

        security_context {
          run_as_non_root = true
          run_as_user     = 10001
          run_as_group    = 10001
          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name    = "bootstrap"
          image   = local.images.watchman
          command = ["python", "-m", "watchman.bootstrap"]

          dynamic "env" {
            for_each = {
              NEXTCLOUD_URL          = "http://nextcloud"
              NEXTCLOUD_ADMIN_USER   = var.nextcloud_admin_user
              NEXTCLOUD_SERVICE_USER = "alexandria"
              LIBRARY_COLLECTIONS    = var.library_collections
              WEBHOOK_URL            = "http://watchman:8001/internal/webhooks/nextcloud"
            }
            content {
              name  = env.key
              value = env.value
            }
          }

          # The admin's and the service account's passwords, and the webhook
          # secret.
          env_from {
            secret_ref {
              name = kubernetes_secret_v1.this["bootstrap"].metadata[0].name
            }
          }

          security_context {
            read_only_root_filesystem  = true
            allow_privilege_escalation = false
            capabilities {
              drop = ["ALL"]
            }
          }

          resources {
            requests = {
              cpu    = "50m"
              memory = "64Mi"
            }
            limits = {
              cpu    = "500m"
              memory = "256Mi"
            }
          }
        }
      }
    }
  }

  wait_for_completion = true

  # The first run also pulls watchman's image onto the node.
  timeouts {
    create = "10m"
    update = "10m"
  }

  depends_on = [kubernetes_deployment_v1.nextcloud]
}

# --- The services ------------------------------------------------------------
#
# They run as the images' user 10001 with a read-only root filesystem and a
# small writable /tmp. Each applies its database migrations when it starts.
#
# A new image reaches them as a rolling update without downtime:
# - One service at a time, librarian, observer and watchman, in the order of
#   their depends_on: the quotas have room for one extra librarian, and the
#   services that consume watchman's events are updated before it.
# - The new pod starts next to the old one, which is only stopped once the new
#   one is ready (max_surge = 1, max_unavailable = 0). The probe's port opens
#   after the migrations and, in librarian, after the model is loaded.
# - The old pod waits 5 seconds before it gets the signal to stop (pre_stop).
#   Requests still reach it while its address is being withdrawn from the
#   Service, and the services close their ports as soon as they get the signal.

# Curation workflow. Port 8000 is the public API; port 8001 receives
# Nextcloud's webhook calls.
resource "kubernetes_deployment_v1" "watchman" {
  metadata {
    name      = "watchman"
    namespace = var.namespace
    labels    = local.labels.watchman
  }

  spec {
    # Written so that "kubectl scale" shows up as drift.
    replicas = 1

    selector {
      match_labels = local.labels.watchman
    }

    strategy {
      type = "RollingUpdate"
      rolling_update {
        max_surge       = "1"
        max_unavailable = "0"
      }
    }

    template {
      metadata {
        labels = local.labels.watchman
      }

      spec {
        automount_service_account_token = false
        enable_service_links            = false
        # The 5 seconds of pre_stop, the 60 that it waits for Nextcloud to store
        # a file, and a margin.
        termination_grace_period_seconds = 75

        security_context {
          run_as_non_root = true
          run_as_user     = 10001
          run_as_group    = 10001
          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name  = "watchman"
          image = local.images.watchman

          dynamic "env" {
            for_each = {
              NEXTCLOUD_URL = "http://nextcloud"
              # Stores the submitted files in the Quarantine folder.
              NEXTCLOUD_SERVICE_USER = "alexandria"
              # Quota check on observer's internal port.
              OBSERVER_INTERNAL_URL = "http://observer:8001"
            }
            content {
              name  = env.key
              value = env.value
            }
          }

          env {
            name  = "PUBLIC_BASE_URL"
            value = local.public_base_url
          }

          # Database and Redis addresses with their passwords, the service
          # account's password, observer's token and the webhook secret.
          env_from {
            secret_ref {
              name = kubernetes_secret_v1.this["watchman"].metadata[0].name
            }
          }

          port {
            name           = "http"
            container_port = 8000
          }

          port {
            name           = "internal"
            container_port = 8001
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }

          readiness_probe {
            http_get {
              path = "/healthz"
              port = "http"
            }
            period_seconds  = 10
            timeout_seconds = 5
          }

          lifecycle {
            pre_stop {
              exec {
                command = ["sleep", "5"]
              }
            }
          }

          security_context {
            read_only_root_filesystem  = true
            allow_privilege_escalation = false
            capabilities {
              drop = ["ALL"]
            }
          }

          resources {
            requests = {
              cpu    = "50m"
              memory = "96Mi"
            }
            limits = {
              cpu    = "500m"
              memory = "384Mi"
            }
          }
        }

        # Uploads larger than 1 MB are spooled here.
        volume {
          name = "tmp"
          empty_dir {
            size_limit = "512Mi"
          }
        }
      }
    }
  }

  # The last of the three to be updated.
  depends_on = [kubernetes_job_v1.bootstrap, kubernetes_deployment_v1.observer]
}

resource "kubernetes_service_v1" "watchman" {
  metadata {
    name      = "watchman"
    namespace = var.namespace
    labels    = local.labels.watchman
  }

  spec {
    type     = "ClusterIP"
    selector = local.labels.watchman

    port {
      name        = "http"
      port        = 8000
      target_port = "http"
    }

    port {
      name        = "internal"
      port        = 8001
      target_port = "internal"
    }
  }
}

# Search and questions over the library. It keeps the embedding model in
# memory.
resource "kubernetes_deployment_v1" "librarian" {
  metadata {
    name      = "librarian"
    namespace = var.namespace
    labels    = local.labels.librarian
  }

  spec {
    replicas = 1

    selector {
      match_labels = local.labels.librarian
    }

    strategy {
      type = "RollingUpdate"
      rolling_update {
        max_surge       = "1"
        max_unavailable = "0"
      }
    }

    template {
      metadata {
        labels = local.labels.librarian
      }

      spec {
        automount_service_account_token = false
        enable_service_links            = false

        security_context {
          run_as_non_root = true
          run_as_user     = 10001
          run_as_group    = 10001
          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name  = "librarian"
          image = local.images.librarian

          dynamic "env" {
            for_each = {
              NEXTCLOUD_URL = "http://nextcloud"
              # Reads the files of the library to index them.
              NEXTCLOUD_SERVICE_USER = "alexandria"
              # Without the language model (in the lab), the questions that
              # need it fail.
              OLLAMA_URL   = "http://ollama:11434"
              OLLAMA_MODEL = var.ollama_model
              # As many threads as Ollama's CPU limit, and one for the
              # embedding model, so that no thread waits for a CPU.
              OLLAMA_NUM_THREAD = tostring(local.ollama_cpus)
              EMBEDDING_THREADS = "1"
            }
            content {
              name  = env.key
              value = env.value
            }
          }

          env {
            name  = "PUBLIC_BASE_URL"
            value = local.public_base_url
          }

          # Database and Redis addresses with their passwords, and the
          # service account's password.
          env_from {
            secret_ref {
              name = kubernetes_secret_v1.this["librarian"].metadata[0].name
            }
          }

          port {
            name           = "http"
            container_port = 8000
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }

          readiness_probe {
            http_get {
              path = "/healthz"
              port = "http"
            }
            period_seconds  = 10
            timeout_seconds = 5
          }

          lifecycle {
            pre_stop {
              exec {
                command = ["sleep", "5"]
              }
            }
          }

          security_context {
            read_only_root_filesystem  = true
            allow_privilege_escalation = false
            capabilities {
              drop = ["ALL"]
            }
          }

          resources {
            requests = {
              cpu    = "200m"
              memory = "512Mi"
            }
            limits = {
              cpu    = "1"
              memory = "1536Mi"
            }
          }
        }

        # librarian needs a writable /tmp under a read-only root filesystem.
        volume {
          name = "tmp"
          empty_dir {
            size_limit = "512Mi"
          }
        }
      }
    }
  }

  # Loading the embedding model takes a while on the Pi.
  timeouts {
    create = "15m"
    update = "15m"
  }

  # As in compose, it starts once the model is downloaded (in prod).
  depends_on = [kubernetes_job_v1.bootstrap, kubernetes_job_v1.ollama_pull]
}

resource "kubernetes_service_v1" "librarian" {
  metadata {
    name      = "librarian"
    namespace = var.namespace
    labels    = local.labels.librarian
  }

  spec {
    type     = "ClusterIP"
    selector = local.labels.librarian

    port {
      name        = "http"
      port        = 8000
      target_port = "http"
    }
  }
}

# Usage, quotas and reports. Port 8000 is the public API; port 8001 answers
# watchman's quota checks.
resource "kubernetes_deployment_v1" "observer" {
  metadata {
    name      = "observer"
    namespace = var.namespace
    labels    = local.labels.observer
  }

  spec {
    replicas = 1

    selector {
      match_labels = local.labels.observer
    }

    strategy {
      type = "RollingUpdate"
      rolling_update {
        max_surge       = "1"
        max_unavailable = "0"
      }
    }

    template {
      metadata {
        labels = local.labels.observer
      }

      spec {
        automount_service_account_token = false
        enable_service_links            = false

        security_context {
          run_as_non_root = true
          run_as_user     = 10001
          run_as_group    = 10001
          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name  = "observer"
          image = local.images.observer

          dynamic "env" {
            for_each = {
              NEXTCLOUD_URL = "http://nextcloud"
              # Reads the members' storage (sub-admin of the members group).
              NEXTCLOUD_OBSERVER_USER = "observer"
              MONTHLY_COST_EUR        = var.monthly_cost_eur
            }
            content {
              name  = env.key
              value = env.value
            }
          }

          env {
            name  = "PUBLIC_BASE_URL"
            value = local.public_base_url
          }

          # Database and Redis addresses with their passwords, the observer
          # account's password and the token of the quota checks.
          env_from {
            secret_ref {
              name = kubernetes_secret_v1.this["observer"].metadata[0].name
            }
          }

          port {
            name           = "http"
            container_port = 8000
          }

          port {
            name           = "internal"
            container_port = 8001
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }

          readiness_probe {
            http_get {
              path = "/healthz"
              port = "http"
            }
            period_seconds  = 10
            timeout_seconds = 5
          }

          lifecycle {
            pre_stop {
              exec {
                command = ["sleep", "5"]
              }
            }
          }

          security_context {
            read_only_root_filesystem  = true
            allow_privilege_escalation = false
            capabilities {
              drop = ["ALL"]
            }
          }

          resources {
            requests = {
              cpu    = "50m"
              memory = "96Mi"
            }
            limits = {
              cpu    = "500m"
              memory = "384Mi"
            }
          }
        }

        volume {
          name = "tmp"
          empty_dir {
            size_limit = "64Mi"
          }
        }
      }
    }
  }

  depends_on = [kubernetes_job_v1.bootstrap, kubernetes_deployment_v1.librarian]
}

resource "kubernetes_service_v1" "observer" {
  metadata {
    name      = "observer"
    namespace = var.namespace
    labels    = local.labels.observer
  }

  spec {
    type     = "ClusterIP"
    selector = local.labels.observer

    port {
      name        = "http"
      port        = 8000
      target_port = "http"
    }

    port {
      name        = "internal"
      port        = 8001
      target_port = "internal"
    }
  }
}
