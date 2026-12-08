# --- Nextcloud ---------------------------------------------------------------

# compose's post-installation hook: right after the installation, it enables
# the apps AlexandrIA needs and creates the groups and the accounts.
resource "kubernetes_config_map_v1" "nextcloud_hooks" {
  metadata {
    name      = "nextcloud-hooks"
    namespace = var.namespace
  }

  data = {
    "10-alexandria.sh" = var.nextcloud_hook_script
  }
}

resource "kubernetes_deployment_v1" "nextcloud" {
  metadata {
    name      = "nextcloud"
    namespace = var.namespace
    labels    = local.labels.nextcloud
  }

  spec {
    replicas = 1
    # The first start installs Nextcloud, which takes several minutes on the
    # Pi.
    progress_deadline_seconds = 1800

    selector {
      match_labels = local.labels.nextcloud
    }

    # Two Nextcloud pods must never run from the installation at once (the
    # cron and the webhook worker only run jobs from it).
    strategy {
      type = "Recreate"
    }

    template {
      metadata {
        labels = local.labels.nextcloud
      }

      spec {
        automount_service_account_token = false
        enable_service_links            = false

        container {
          name  = "nextcloud"
          image = local.images.nextcloud

          # Automatic installation on the first start.
          dynamic "env" {
            for_each = {
              POSTGRES_HOST        = var.postgres_host
              POSTGRES_DB          = "nextcloud"
              POSTGRES_USER        = "nextcloud"
              REDIS_HOST           = var.redis_host
              NEXTCLOUD_ADMIN_USER = var.nextcloud_admin_user
            }
            content {
              name  = env.key
              value = env.value
            }
          }

          # Only read at the installation. "nextcloud" is the host name the
          # services use; the public address is known before the ingress
          # exists.
          env {
            name  = "NEXTCLOUD_TRUSTED_DOMAINS"
            value = "localhost nextcloud ${var.public_host}"
          }

          # Behind the ingress proxy, read on every request: the proxies (pod
          # addresses) may pass on the client's address, and the links that
          # Nextcloud writes use HTTPS and the public address.
          dynamic "env" {
            for_each = {
              TRUSTED_PROXIES   = "10.42.0.0/16"
              OVERWRITEPROTOCOL = "https"
            }
            content {
              name  = env.key
              value = env.value
            }
          }

          env {
            name  = "OVERWRITECLIURL"
            value = local.public_base_url
          }

          # The database, admin and Redis passwords, and those of the accounts
          # that the post-installation hook creates.
          env_from {
            secret_ref {
              name = kubernetes_secret_v1.this["nextcloud"].metadata[0].name
            }
          }

          port {
            name           = "http"
            container_port = 80
          }

          volume_mount {
            name       = "html"
            mount_path = "/var/www/html"
          }

          volume_mount {
            name       = "data"
            mount_path = "/var/www/html/data"
          }

          volume_mount {
            name       = "hooks"
            mount_path = "/docker-entrypoint-hooks.d/post-installation/10-alexandria.sh"
            sub_path   = "10-alexandria.sh"
            read_only  = true
          }

          # status.php answers before the installation is complete, so check
          # the flag.
          readiness_probe {
            exec {
              command = ["sh", "-c", "curl -fsS http://localhost/status.php | grep -q '\"installed\":true'"]
            }
            period_seconds  = 10
            timeout_seconds = 5
          }

          resources {
            requests = {
              cpu    = "200m"
              memory = "256Mi"
            }
            limits = {
              cpu    = "1"
              memory = "1Gi"
            }
          }
        }

        volume {
          name = "html"
          persistent_volume_claim {
            claim_name = var.volume_claims["nextcloud-html"]
          }
        }

        volume {
          name = "data"
          persistent_volume_claim {
            claim_name = var.volume_claims["nextcloud-data"]
          }
        }

        # The image only runs executable hooks.
        volume {
          name = "hooks"
          config_map {
            name         = kubernetes_config_map_v1.nextcloud_hooks.metadata[0].name
            default_mode = "0755"
          }
        }
      }
    }
  }

  timeouts {
    create = "30m"
  }
}

resource "kubernetes_service_v1" "nextcloud" {
  metadata {
    name      = "nextcloud"
    namespace = var.namespace
    labels    = local.labels.nextcloud
  }

  spec {
    type     = "ClusterIP"
    selector = local.labels.nextcloud

    port {
      name        = "http"
      port        = 80
      target_port = "http"
    }
  }
}

# --- Nextcloud's background jobs ---------------------------------------------
#
# Both run from Nextcloud's volumes, whose config.php reads REDIS_HOST and
# REDIS_HOST_PASSWORD on every start. They come after watchman, since
# Nextcloud never sends a failed webhook call again.

# Runs Nextcloud's background jobs every 5 minutes.
resource "kubernetes_deployment_v1" "nextcloud_cron" {
  metadata {
    name      = "nextcloud-cron"
    namespace = var.namespace
    labels    = local.labels["nextcloud-cron"]
  }

  spec {
    replicas = 1

    selector {
      match_labels = local.labels["nextcloud-cron"]
    }

    template {
      metadata {
        labels = local.labels["nextcloud-cron"]
      }

      spec {
        automount_service_account_token = false
        enable_service_links            = false

        container {
          name    = "nextcloud-cron"
          image   = local.images.nextcloud
          command = ["/cron.sh"]

          env {
            name  = "REDIS_HOST"
            value = var.redis_host
          }

          env {
            name = "REDIS_HOST_PASSWORD"
            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.this["nextcloud"].metadata[0].name
                key  = "REDIS_HOST_PASSWORD"
              }
            }
          }

          volume_mount {
            name       = "html"
            mount_path = "/var/www/html"
          }

          volume_mount {
            name       = "data"
            mount_path = "/var/www/html/data"
          }

          resources {
            requests = {
              cpu    = "10m"
              memory = "48Mi"
            }
            limits = {
              cpu    = "500m"
              memory = "256Mi"
            }
          }
        }

        volume {
          name = "html"
          persistent_volume_claim {
            claim_name = var.volume_claims["nextcloud-html"]
          }
        }

        volume {
          name = "data"
          persistent_volume_claim {
            claim_name = var.volume_claims["nextcloud-data"]
          }
        }
      }
    }
  }

  depends_on = [kubernetes_deployment_v1.watchman]
}

# Sends Nextcloud's webhook calls to watchman as soon as they are queued,
# instead of on the next cron run.
resource "kubernetes_deployment_v1" "nextcloud_webhooks" {
  metadata {
    name      = "nextcloud-webhooks"
    namespace = var.namespace
    labels    = local.labels["nextcloud-webhooks"]
  }

  spec {
    replicas = 1

    selector {
      match_labels = local.labels["nextcloud-webhooks"]
    }

    template {
      metadata {
        labels = local.labels["nextcloud-webhooks"]
      }

      spec {
        automount_service_account_token = false
        enable_service_links            = false

        container {
          name    = "nextcloud-webhooks"
          image   = local.images.nextcloud
          command = ["php", "/var/www/html/occ", "background-job:worker", "OCA\\WebhookListeners\\BackgroundJobs\\WebhookCall"]

          # occ runs as the owner of config.php: www-data.
          security_context {
            run_as_user  = 33
            run_as_group = 33
          }

          env {
            name  = "REDIS_HOST"
            value = var.redis_host
          }

          env {
            name = "REDIS_HOST_PASSWORD"
            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.this["nextcloud"].metadata[0].name
                key  = "REDIS_HOST_PASSWORD"
              }
            }
          }

          volume_mount {
            name       = "html"
            mount_path = "/var/www/html"
          }

          volume_mount {
            name       = "data"
            mount_path = "/var/www/html/data"
          }

          resources {
            requests = {
              cpu    = "10m"
              memory = "48Mi"
            }
            limits = {
              cpu    = "500m"
              memory = "256Mi"
            }
          }
        }

        volume {
          name = "html"
          persistent_volume_claim {
            claim_name = var.volume_claims["nextcloud-html"]
          }
        }

        volume {
          name = "data"
          persistent_volume_claim {
            claim_name = var.volume_claims["nextcloud-data"]
          }
        }
      }
    }
  }

  depends_on = [kubernetes_deployment_v1.watchman]
}
