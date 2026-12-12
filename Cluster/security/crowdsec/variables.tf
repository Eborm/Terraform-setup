variable "crowdsec_version" {
  description = "CrowdSec Helm chart version."
  type        = string
  default     = "0.24.2"
}

variable "namespace" {
  description = "Namespace for CrowdSec."
  type        = string
  default     = "crowdsec"
}

variable "storage_class_name" {
  description = "StorageClass used for CrowdSec persistent storage."
  type        = string
  default     = "truenas-nfs"
}

variable "data_size" {
  description = "Persistent size for CrowdSec data."
  type        = string
  default     = "1Gi"
}

variable "config_size" {
  description = "Persistent size for CrowdSec configuration."
  type        = string
  default     = "100Mi"
}

variable "crowdsec_bouncer_key" {
  description = "Shared key for the Traefik bouncer."
  type        = string
  sensitive   = true
}

variable "postrender_runtime" {
  description = "Executable used for the Helm post-renderer: bash on WSL/Linux or pwsh on native Windows."
  type        = string
  default     = "bash"

  validation {
    condition     = contains(["bash", "pwsh"], var.postrender_runtime)
    error_message = "postrender_runtime must be either bash or pwsh."
  }
}