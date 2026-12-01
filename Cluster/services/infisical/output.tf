output "namespace" {
  description = "Namespace where Infisical is deployed."
  value       = kubernetes_namespace_v1.infisical.metadata[0].name
}

output "service_name" {
  description = "Internal Infisical Kubernetes service."
  value       = "infisical"
}

output "service_port" {
  description = "Internal Infisical HTTP service port."
  value       = 8080
}

output "url" {
  description = "Infisical Tailscale HTTPS URL."
  value       = var.site_url
}