# The cluster account for GitHub Actions, the ServiceAccount "deployer", and
# everything it may do. It has its own root because it is applied by hand with
# the cluster's admin key, never by the account itself: nothing that runs as
# the account can change its rights.
#
# It is for two things on prod: the drift audit (terraform plan) and the
# deployment of new images (terraform apply with another image_tag). So it may
# read everything Terraform manages in prod's two namespaces, and change only
# what a new image_tag changes: the three services' Deployments and the
# bootstrap Job.
#
# What it must never get, whatever a later change needs:
#   - any verb on Roles, ClusterRoles or their bindings, on ServiceAccounts or
#     their tokens, or "impersonate": it could widen its own rights;
#   - more than "get" on the two Namespaces: their labels enforce Pod
#     Security's baseline level, which keeps a pod it starts from asking for
#     privileges or for the node's files and network;
#   - more than "get" on the ProxyClass: it sets the image and the privileges
#     of the proxy's pod, which runs in the tailscale namespace, beside the
#     operator's secrets;
#   - anything in the tailscale or kube-system namespaces, or cluster-wide
#     beyond the two rules of the ClusterRole below;
#   - pods/exec, pods/log, or write access to the Services and the Ingress:
#     the Tailscale operator acts on their annotations, which can add devices
#     to the tailnet or open an address to the Internet.

locals {
  # Prod's namespaces, which the platform root creates, and the namespace of
  # Terraform's state, which is made by hand (README section 10.12).
  state_namespace = "terraform-state"
  apps_namespace  = "alexandria"
  data_namespace  = "alexandria-data"

  labels = {
    "app.kubernetes.io/name"    = "deployer"
    "app.kubernetes.io/part-of" = "alexandria"
  }
}

# In the state's namespace, where the account can't start pods: the ones it may
# start, in the apps namespace, can't run as it.
resource "kubernetes_service_account_v1" "deployer" {
  metadata {
    name      = "deployer"
    namespace = local.state_namespace
    labels    = local.labels
  }

  automount_service_account_token = false

  # A new ServiceAccount, even with the same name, makes every token of the
  # old one invalid, the one stored at GitHub included.
  lifecycle {
    prevent_destroy = true
  }
}

# Terraform's state. The kubernetes backend finds a state by listing the
# namespace's Secrets with a label selector, and such a list can't be limited
# to some names: the account can read every state kept here (prod's, the
# lab's, the operator's and this root's), with the platform's passwords in
# them. It can write prod's state and take prod's lock, and nothing else. It
# needs no "create": both exist since prod's first apply.
resource "kubernetes_role_v1" "state" {
  metadata {
    name      = "deployer"
    namespace = local.state_namespace
    labels    = local.labels
  }

  rule {
    api_groups = [""]
    resources  = ["secrets"]
    verbs      = ["list"]
  }

  rule {
    api_groups     = [""]
    resources      = ["secrets"]
    resource_names = ["tfstate-prod-alexandria"]
    verbs          = ["get", "update"]
  }

  rule {
    api_groups     = ["coordination.k8s.io"]
    resources      = ["leases"]
    resource_names = ["lock-tfstate-prod-alexandria"]
    verbs          = ["get", "update"]
  }
}

# The apps namespace. Read: every kind of object that Terraform manages there,
# the Namespace included, one object at a time (no "list" and no "watch").
# Change: the three services' Deployments, patched in place, and the bootstrap
# Job, which runs watchman's image and can't change in place, so it is deleted
# and created again ("create" can't be limited by name).
resource "kubernetes_role_v1" "apps" {
  metadata {
    name      = "deployer"
    namespace = local.apps_namespace
    labels    = local.labels
  }

  rule {
    api_groups = [""]
    resources = [
      "namespaces",
      "secrets",
      "configmaps",
      "persistentvolumeclaims",
      "services",
      "limitranges",
      "resourcequotas",
    ]
    verbs = ["get"]
  }

  rule {
    api_groups = ["apps"]
    resources  = ["deployments"]
    verbs      = ["get"]
  }

  rule {
    api_groups = ["batch"]
    resources  = ["jobs"]
    verbs      = ["get"]
  }

  rule {
    api_groups = ["networking.k8s.io"]
    resources  = ["networkpolicies", "ingresses"]
    verbs      = ["get"]
  }

  rule {
    api_groups     = ["apps"]
    resources      = ["deployments"]
    resource_names = ["watchman", "librarian", "observer"]
    verbs          = ["patch"]
  }

  rule {
    api_groups = ["batch"]
    resources  = ["jobs"]
    verbs      = ["create"]
  }

  rule {
    api_groups     = ["batch"]
    resources      = ["jobs"]
    resource_names = ["bootstrap"]
    verbs          = ["delete"]
  }
}

# The data namespace: read only, for the drift audit. New images change
# nothing here.
resource "kubernetes_role_v1" "data" {
  metadata {
    name      = "deployer"
    namespace = local.data_namespace
    labels    = local.labels
  }

  rule {
    api_groups = [""]
    resources = [
      "namespaces",
      "secrets",
      "configmaps",
      "persistentvolumeclaims",
      "services",
      "limitranges",
      "resourcequotas",
    ]
    verbs = ["get"]
  }

  rule {
    api_groups = ["apps"]
    resources  = ["deployments"]
    verbs      = ["get"]
  }

  rule {
    api_groups = ["networking.k8s.io"]
    resources  = ["networkpolicies"]
    verbs      = ["get"]
  }
}

# Each Role is given to the account in its own namespace.
resource "kubernetes_role_binding_v1" "deployer" {
  for_each = {
    state = kubernetes_role_v1.state
    apps  = kubernetes_role_v1.apps
    data  = kubernetes_role_v1.data
  }

  metadata {
    name      = "deployer"
    namespace = each.value.metadata[0].namespace
    labels    = local.labels
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = each.value.metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.deployer.metadata[0].name
    namespace = kubernetes_service_account_v1.deployer.metadata[0].namespace
  }
}

# Outside any namespace, the two things that a plan of prod reads: the list of
# resource definitions (the kubernetes_manifest resource lists them all at
# every plan, and they hold no secret) and prod's ProxyClass.
resource "kubernetes_cluster_role_v1" "deployer" {
  metadata {
    name   = "alexandria-deployer"
    labels = local.labels
  }

  rule {
    api_groups = ["apiextensions.k8s.io"]
    resources  = ["customresourcedefinitions"]
    verbs      = ["list"]
  }

  rule {
    api_groups     = ["tailscale.com"]
    resources      = ["proxyclasses"]
    resource_names = ["alexandria"]
    verbs          = ["get"]
  }
}

resource "kubernetes_cluster_role_binding_v1" "deployer" {
  metadata {
    name   = "alexandria-deployer"
    labels = local.labels
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role_v1.deployer.metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.deployer.metadata[0].name
    namespace = kubernetes_service_account_v1.deployer.metadata[0].namespace
  }
}
