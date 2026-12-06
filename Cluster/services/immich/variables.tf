variable "hostname" {
  description = "External hostname used for Immich."
  type        = string
}

variable "storage_server_ip" {
  description = "IP address of the TrueNAS server."
  type        = string
}

variable "immich_media_path" {
  description = "Existing TrueNAS dataset for Immich media."
  type        = string
}

variable "immich_postgres_path" {
  description = "Existing TrueNAS dataset for Immich PostgreSQL."
  type        = string
}

variable "db_password" {
  description = "Password for the Immich PostgreSQL database."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9]{32,}$", var.db_password))
    error_message = "The Immich database password must contain at least 32 alphanumeric characters."
  }
}

variable "immich_version" {
  description = "Immich server and machine-learning image version."
  type        = string
  default     = "release"
}

variable "uid" {
  description = "UID used by Immich and PostgreSQL containers."
  type        = number
  default     = 3000
}

variable "gid" {
  description = "GID used by Immich and PostgreSQL containers."
  type        = number
  default     = 3000
}