variable "traefik_version" {
  type    = string
  default = "41.6.0"
}

variable "ingress_ip" {
  type    = string
  default = "192.168.68.190"
}

variable "domain" {
  type    = string
  default = "bramwesel.me"
}

variable "certificate_issuer" {
  description = "ClusterIssuer used for the Traefik certificate."
  type        = string
  default     = "letsencrypt-production"
}

variable "crowdsec_bouncer_key" {
  description = "Shared key for the CrowdSec Traefik bouncer."
  type        = string
  sensitive   = true
}

variable "coraza_engine_mode" {
  description = "Coraza rule engine mode for the global Traefik middleware"
  type        = string
  default     = "DetectionOnly"

  validation {
    condition     = contains(["DetectionOnly", "On"], var.coraza_engine_mode)
    error_message = "coraza_engine_mode must be DetectionOnly or On."
  }
}