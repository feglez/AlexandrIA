variable "namespace" {
  description = "Namespace of Nextcloud and the services."
  type        = string
}

variable "llm" {
  description = "Whether the environment runs the language model (Ollama and the Job that downloads its model)."
  type        = bool
}

variable "image_tag" {
  description = "Tag of the watchman, librarian and observer images."
  type        = string
}

variable "public_host" {
  description = "Host name of the environment's ingress: a trusted domain of Nextcloud and the base of the services' links."
  type        = string
  sensitive   = true
}

variable "postgres_host" {
  description = "PostgreSQL's host name inside the cluster."
  type        = string
}

variable "redis_host" {
  description = "Redis's host name inside the cluster."
  type        = string
}

variable "secrets" {
  description = "Keys of each Secret of the namespace: nextcloud, bootstrap, watchman, librarian and observer."
  type        = map(map(string))
  sensitive   = true
}

variable "volume_claims" {
  description = "PersistentVolumeClaim of each volume: nextcloud-html, nextcloud-data and, with the language model, ollama-models."
  type        = map(string)
}

variable "nextcloud_hook_script" {
  description = "Content of compose/nextcloud/hooks/post-installation/10-alexandria.sh."
  type        = string
}

variable "nextcloud_admin_user" {
  description = "Name of Nextcloud's administrator."
  type        = string
}

variable "library_collections" {
  description = "Top-level folders of the library, separated by commas."
  type        = string
}

variable "monthly_cost_eur" {
  description = "Running cost of the platform in euros a month, which observer's report splits among the members."
  type        = string
}

variable "ollama_model" {
  description = "Model that Ollama downloads and librarian answers questions with."
  type        = string
}
