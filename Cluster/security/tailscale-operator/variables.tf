
variable "oauth_client_id" {
  description = "Tailscale Kubernetes Operator OAuth client ID."
  type        = string
  sensitive   = true
}

variable "oauth_client_secret" {
  description = "Tailscale Kubernetes Operator OAuth client secret."
  type        = string
  sensitive   = true
}

variable "chart_version" {
  description = "Tailscale Kubernetes Operator Helm chart version."
  type        = string
}
