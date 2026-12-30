variable "namespace" {
  description = "Existing namespace where Grafana will run"
  type        = string
}

variable "hostname" {
  description = "External hostname for Grafana"
  type        = string
}

variable "chart_version" {
  description = "Pinned Grafana Helm chart version"
  type        = string
  default     = "13.2.8"
}

variable "image_tag" {
  description = "Grafana image tag. Chart 13.2.8 ships 13.2.3 and no chart carries 13.2.9 yet, so the tag is set here. Keep the -distroless suffix, the chart image has no shell."
  type        = string
  default     = "13.2.9-distroless"

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+-distroless$", var.image_tag))
    error_message = "image_tag must look like 13.2.9-distroless."
  }
}

variable "admin_password" {
  description = "Grafana admin password"
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.admin_password) >= 32
    error_message = "Grafana admin password must be at least 32 characters."
  }
}

variable "storage_class_name" {
  description = "StorageClass used for Grafana persistent storage"
  type        = string
  default     = "truenas-iscsi"
}

variable "storage_size" {
  description = "Size of Grafana persistent storage"
  type        = string
  default     = "5Gi"
}