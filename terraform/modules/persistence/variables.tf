variable "namespace" {
  description = "Namespace of PostgreSQL and Redis."
  type        = string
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
