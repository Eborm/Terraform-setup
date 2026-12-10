variable "namespace" {
  description = "Namespace for n8n."
  type        = string
  default     = "n8n"
}

variable "n8n_version" {
  description = "n8n and task runner image version (n8nio/n8n and n8nio/runners must match). Pin an exact release, never a moving tag like \"stable\"."
  type        = string
  default     = "2.50.9"

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.n8n_version))
    error_message = "n8n_version must be an exact release such as 2.50.9."
  }
}

variable "tailscale_hostname" {
  description = "Short hostname assigned to the Tailscale ingress."
  type        = string
  default     = "n8n"
}

variable "tailnet_domain" {
  description = "Tailnet DNS suffix, for example tail1e7df1.ts.net. Together with tailscale_hostname it forms the editor and webhook URL."
  type        = string
}

variable "storage_class_name" {
  description = "StorageClass for the n8n data volume. SQLite needs a block device (iSCSI), not NFS."
  type        = string
  default     = "truenas-iscsi"
}

variable "storage_size" {
  description = "Size of the n8n data volume (SQLite database, event logs, binary data). Can be increased later."
  type        = string
  default     = "5Gi"
}

variable "storage_server_ip" {
  description = "IP address of the TrueNAS NFS server that holds the data to import."
  type        = string
}

variable "import_path" {
  description = "TrueNAS NFS path with an existing n8n data folder to copy onto the new volume on first start. It is mounted read-only and never changed. Set to null after a successful import."
  type        = string
  default     = null
}

variable "timezone" {
  description = "Timezone for n8n schedules (GENERIC_TIMEZONE) and logs (TZ)."
  type        = string
  default     = "Europe/Amsterdam"
}

variable "avoid_nodes" {
  description = "Node hostnames n8n must not run on."
  type        = list(string)
  default     = []
}

variable "encryption_key" {
  description = "N8N_ENCRYPTION_KEY that encrypts stored credentials. Must match the encryptionKey in the imported config file, or n8n refuses to start."
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.encryption_key) >= 32
    error_message = "The n8n encryption key must be at least 32 characters."
  }
}

variable "runners_auth_token" {
  description = "Shared token between n8n and its task runner sidecar (N8N_RUNNERS_AUTH_TOKEN)."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9]{32,}$", var.runners_auth_token))
    error_message = "The runners auth token must contain at least 32 alphanumeric characters."
  }
}
