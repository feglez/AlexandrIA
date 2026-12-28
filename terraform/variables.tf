variable "kubeconfig_path" {
  description = "Path of the kubeconfig file that reaches the cluster. It is never committed."
  type        = string
  default     = "~/.kube/config"
}

variable "kube_context" {
  description = "Context of the kubeconfig file to use."
  type        = string
  default     = "alexandria"
}

variable "tailnet_domain" {
  description = "MagicDNS suffix of the tailnet (<name>.ts.net), part of the platform's public address. Kept out of the plan's output."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[a-z0-9-]+\\.ts\\.net$", var.tailnet_domain))
    error_message = "Set tailnet_domain in terraform.tfvars to the tailnet's MagicDNS suffix, in lowercase (README section 10.5)."
  }
}

variable "secrets" {
  description = "Passwords and tokens of the platform, the same values as in .env.example. Set in terraform.tfvars, which Git ignores."
  type = object({
    postgres_password           = string
    nextcloud_db_password       = string
    watchman_db_password        = string
    librarian_db_password       = string
    observer_db_password        = string
    redis_password              = string
    nextcloud_admin_password    = string
    alexandria_service_password = string
    observer_account_password   = string
    demo_alice_password         = string
    demo_bob_password           = string
    demo_carol_password         = string
    observer_internal_token     = string
    webhook_secret              = string
  })
  sensitive = true

  # Some values end up inside URLs and Nextcloud needs at least 10 characters.
  # The placeholders of terraform.tfvars.example are refused, so a value that
  # was never filled in can't reach the cluster.
  validation {
    condition = alltrue([
      for value in values(var.secrets) :
      can(regex("^[A-Za-z0-9_-]{10,}$", value)) && !startswith(value, "change-me")
    ])
    error_message = "Every value in secrets needs at least 10 letters, digits, \"-\" or \"_\", and none may be a placeholder. Fill terraform.tfvars as README section 10.5 says."
  }
}

variable "image_tag" {
  description = "Tag of the watchman, librarian and observer images on GitHub Container Registry, published by CI."
  type        = string
  default     = "sha-ae01dcd"
}

variable "funnel" {
  description = "Whether Tailscale Funnel opens prod's address to the Internet. The lab is never opened."
  type        = bool
  default     = false
}

variable "nextcloud_admin_user" {
  description = "Name of Nextcloud's administrator, created at the installation."
  type        = string
  default     = "admin"
}

variable "library_collections" {
  description = "Top-level folders of the library that accept submissions, separated by commas."
  type        = string
  default     = "Manuals,Invoices,Contracts,Medical,School,Taxes"
}

variable "monthly_cost_eur" {
  description = "Running cost of the platform in euros a month, which observer's monthly report splits among the members."
  type        = string
  default     = "5.40"
}

variable "ollama_model" {
  description = "Model that Ollama downloads and librarian answers questions with (prod only)."
  type        = string
  default     = "qwen2.5:1.5b"
}
