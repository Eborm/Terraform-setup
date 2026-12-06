variable "namespace" {
  description = "Kubernetes namespace for Infisical."
  type        = string
  default     = "infisical"
}

variable "chart_version" {
  description = "Infisical Helm chart version."
  type        = string
  default     = "1.12.0"
}

variable "site_url" {
  description = "External HTTPS URL used by Infisical."
  type        = string
}

variable "tailscale_hostname" {
  description = "Short hostname assigned to the Tailscale ingress."
  type        = string
  default     = "infisical"
}

variable "storage_class_name" {
  description = "TrueNAS StorageClass for PostgreSQL and Redis."
  type        = string
  default     = "truenas-nfs-postgres"
}

variable "postgres_storage_size" {
  description = "Persistent storage allocated to PostgreSQL."
  type        = string
  default     = "10Gi"
}

variable "redis_storage_size" {
  description = "Persistent storage allocated to Redis."
  type        = string
  default     = "2Gi"
}

variable "postgres_image" {
  description = "Pinned PostgreSQL container image."
  type        = string
  default     = "postgres:16.16-bookworm"
}

variable "redis_image" {
  description = "Pinned Redis container image."
  type        = string
  default     = "redis:7.4.12-bookworm"
}

variable "infisical_image_tag" {
  description = "Infisical application image version."
  type        = string
  default     = "v0.167.0"
}

variable "encryption_key" {
  description = "Infisical encryption key."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[0-9a-fA-F]{32}$", var.encryption_key))
    error_message = "The Infisical encryption key must be exactly 32 hexadecimal characters."
  }
}

variable "auth_secret" {
  description = "Infisical authentication secret."
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.auth_secret) >= 32
    error_message = "The Infisical authentication secret must be at least 32 characters."
  }
}

variable "postgres_admin_password" {
  description = "PostgreSQL administrative password."
  type        = string
  sensitive   = true
}

variable "postgres_password" {
  description = "Dedicated Infisical PostgreSQL user password."
  type        = string
  sensitive   = true
}

variable "redis_password" {
  description = "Redis authentication password."
  type        = string
  sensitive   = true
}

variable "smtp_username" {
  description = "SMTP username. Also used as the sender address."
  type        = string
  sensitive   = true
  default     = ""
}

variable "smtp_password" {
  description = "SMTP password."
  type        = string
  sensitive   = true
  default     = ""
}