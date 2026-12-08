# --- Language model (only where the environment has it) ----------------------

# Writes the answers to the questions that librarian sends it.
resource "kubernetes_deployment_v1" "ollama" {
  count = var.llm ? 1 : 0

  metadata {
    name      = "ollama"
    namespace = var.namespace
    labels    = local.labels.ollama
  }

  spec {
    replicas = 1
    # The first start pulls an image of about 3 GB onto the Pi.
    progress_deadline_seconds = 1800

    selector {
      match_labels = local.labels.ollama
    }

    # Two pods must never share the models' volume.
    strategy {
      type = "Recreate"
    }

    template {
      metadata {
        labels = local.labels.ollama
      }

      spec {
        automount_service_account_token = false
        enable_service_links            = false

        container {
          name  = "ollama"
          image = local.images.ollama

          # One answer at a time, with one model in memory.
          env {
            name  = "OLLAMA_NUM_PARALLEL"
            value = "1"
          }

          env {
            name  = "OLLAMA_MAX_LOADED_MODELS"
            value = "1"
          }

          port {
            name           = "http"
            container_port = 11434
          }

          volume_mount {
            name       = "models"
            mount_path = "/root/.ollama"
          }

          readiness_probe {
            exec {
              command = ["ollama", "list"]
            }
            period_seconds  = 10
            timeout_seconds = 5
          }

          resources {
            requests = {
              cpu    = "250m"
              memory = "512Mi"
            }
            limits = {
              cpu    = tostring(local.ollama_cpus)
              memory = "3Gi"
            }
          }
        }

        volume {
          name = "models"
          persistent_volume_claim {
            claim_name = var.volume_claims["ollama-models"]
          }
        }
      }
    }
  }

  timeouts {
    create = "30m"
  }

  # Alongside bootstrap, once Nextcloud is installed.
  depends_on = [kubernetes_deployment_v1.nextcloud]
}

resource "kubernetes_service_v1" "ollama" {
  count = var.llm ? 1 : 0

  metadata {
    name      = "ollama"
    namespace = var.namespace
    labels    = local.labels.ollama
  }

  spec {
    type     = "ClusterIP"
    selector = local.labels.ollama

    port {
      name        = "http"
      port        = 11434
      target_port = "http"
    }
  }
}

# One-shot job: downloads the model into the models volume, about 1 GB. It
# runs when the Job is created; librarian starts after it.
resource "kubernetes_job_v1" "ollama_pull" {
  count = var.llm ? 1 : 0

  metadata {
    name      = "ollama-pull"
    namespace = var.namespace
    labels    = local.labels["ollama-pull"]
  }

  spec {
    backoff_limit = 6

    template {
      metadata {
        labels = local.labels["ollama-pull"]
      }

      spec {
        restart_policy                  = "Never"
        automount_service_account_token = false
        enable_service_links            = false

        container {
          name  = "ollama-pull"
          image = local.images.ollama
          args  = ["pull", var.ollama_model]

          env {
            name  = "OLLAMA_HOST"
            value = "ollama:11434"
          }

          resources {
            requests = {
              cpu    = "10m"
              memory = "32Mi"
            }
            limits = {
              cpu    = "200m"
              memory = "128Mi"
            }
          }
        }
      }
    }
  }

  wait_for_completion = true

  timeouts {
    create = "30m"
    update = "30m"
  }

  depends_on = [kubernetes_deployment_v1.ollama, kubernetes_service_v1.ollama]
}
