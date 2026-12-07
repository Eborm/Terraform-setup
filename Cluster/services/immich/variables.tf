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
  description = "Immich server and machine-learning image version. Pin an exact release, never a moving tag like \"release\"."
  type        = string
  default     = "v3.4.2"

  validation {
    condition     = can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+$", var.immich_version))
    error_message = "immich_version must be an exact release such as v3.4.2."
  }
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

variable "postgres_on_iscsi" {
  description = "Run PostgreSQL on an iSCSI volume from TrueNAS instead of the NFS dataset. Switching starts PostgreSQL on an EMPTY volume: dump first, restore after."
  type        = bool
  default     = false
}

variable "postgres_iscsi_size" {
  description = "Size of the iSCSI volume for PostgreSQL. Can be increased later."
  type        = string
  default     = "20Gi"
}