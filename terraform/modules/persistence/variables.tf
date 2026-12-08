variable "data_namespace" {
  description = "Namespace of PostgreSQL and Redis."
  type        = string
}

variable "apps_namespace" {
  description = "Namespace of Nextcloud and the services, where the volumes of Nextcloud and the language model go."
  type        = string
}

variable "llm" {
  description = "Whether the environment runs the language model, which needs a volume for its models."
  type        = bool
}

variable "postgres_secret" {
  description = "Keys of the postgres Secret: POSTGRES_PASSWORD and the password of each database."
  type        = map(string)
  sensitive   = true
}

variable "redis_secret" {
  description = "Keys of the redis Secret: REDIS_PASSWORD."
  type        = map(string)
  sensitive   = true
}

variable "postgres_init_script" {
  description = "Content of compose/postgres/initdb/01-databases.sh."
  type        = string
}
