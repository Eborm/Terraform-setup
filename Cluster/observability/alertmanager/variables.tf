variable "namespace" {
  description = "Existing namespace for Alertmanager"
  type        = string
}

variable "replicas" {
  description = "Number of Alertmanager replicas"
  type        = number
  default     = 1
}

variable "retention" {
  description = "How long Alertmanager retains notification and silence state"
  type        = string
  default     = "120h"
}

variable "storage_class_name" {
  description = "StorageClass for the Alertmanager volume (silences and notification log)."
  type        = string
  default     = "truenas-iscsi"
}

variable "storage_size" {
  description = "Size of the Alertmanager volume."
  type        = string
  default     = "1Gi"
}

variable "ntfy_url" {
  description = "ntfy webhook URL for Alertmanager notifications"
  type        = string
}

variable "ntfy_alertmanager_token" {
  description = "Access token used by Alertmanager to authenticate with ntfy"
  type        = string
  sensitive   = true
}
variable "alert_email_to" {
  description = "Address that receives critical alerts by email. null disables the email receiver."
  type        = string
  default     = null
  sensitive   = true
}

variable "alert_email_from" {
  description = "Sender address and SMTP login for alert email (for Gmail, the account that owns the app password)."
  type        = string
  default     = null
  sensitive   = true
}

variable "smtp_smarthost" {
  description = "SMTP server and port for alert email (STARTTLS)."
  type        = string
  default     = "smtp.gmail.com:587"
}

variable "smtp_password" {
  description = "SMTP password for alert email (for Gmail, an app password)."
  type        = string
  default     = null
  sensitive   = true
}

variable "healthchecks_ping_url" {
  description = "healthchecks.io ping URL for the Watchdog dead man's switch. null drops Watchdog."
  type        = string
  default     = null
  sensitive   = true
}