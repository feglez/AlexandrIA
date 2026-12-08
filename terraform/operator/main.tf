# The Tailscale Kubernetes operator, which runs a proxy on the tailnet for
# each Ingress of class "tailscale". It has its own root because the platform
# declares a ProxyClass, whose definition (CRD) the chart installs: Terraform
# needs it in the cluster before it can plan the platform.
#
# The tailscale namespace and the operator's OAuth client Secret,
# operator-oauth, are made by hand (README section 10.12), so the client
# secret is never in Terraform's state, its plan or Helm's release history.

locals {
  namespace     = "tailscale"
  ingress_class = "tailscale"

  # No logs sent to Tailscale and no port asked of the home router. The
  # platform's ProxyClasses set the same for the proxies.
  tailscale_env = [
    { name = "TS_NO_LOGS_NO_SUPPORT", value = "true" },
    { name = "TS_DISABLE_PORTMAPPER", value = "true" },
  ]
}

# Requests and limits for any container that sets none, and the largest
# container allowed. The ingress proxies run in this namespace too.
resource "kubernetes_limit_range_v1" "tailscale" {
  metadata {
    name      = "limits"
    namespace = local.namespace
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
      max = {
        cpu    = "500m"
        memory = "256Mi"
      }
    }
  }
}

# What the operator and the proxies may reserve together, counted with the
# platform's quotas against the node's allocatable.
resource "kubernetes_resource_quota_v1" "tailscale" {
  metadata {
    name      = "quota"
    namespace = local.namespace
  }

  spec {
    hard = {
      "requests.cpu"    = "200m"
      "requests.memory" = "256Mi"
      "limits.cpu"      = "2"
      "limits.memory"   = "1Gi"
    }
  }
}

resource "helm_release" "tailscale_operator" {
  name             = "tailscale-operator"
  repository       = "https://pkgs.tailscale.com/helmcharts"
  chart            = "tailscale-operator"
  version          = var.chart_version
  namespace        = local.namespace
  create_namespace = false

  # oauth.* stays unset: the operator reads its credentials from the
  # operator-oauth Secret.
  values = [yamlencode({
    ingressClass = {
      name = local.ingress_class
    }
    operatorConfig = {
      extraEnv = local.tailscale_env
      resources = {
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
  })]

  # The first install pulls the operator's image onto the Pi and logs in to
  # the tailnet.
  timeout = 600

  # The operator removes each proxy and its tailnet device when an Ingress is
  # deleted, so it must outlive the environments.
  lifecycle {
    prevent_destroy = true
  }

  depends_on = [kubernetes_limit_range_v1.tailscale, kubernetes_resource_quota_v1.tailscale]
}
