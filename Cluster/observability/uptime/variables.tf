variable "namespace" {
  description = "Existing namespace for the blackbox exporter"
  type        = string
}

variable "chart_version" {
  description = "prometheus-blackbox-exporter Helm chart version"
  type        = string
}

variable "sites" {
  description = "Public sites to probe through Cloudflare: name (the target label) => URL"
  type        = map(string)
}

variable "probe_interval" {
  description = "How often each site is probed"
  type        = string
  default     = "60s"
}
