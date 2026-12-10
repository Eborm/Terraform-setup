output "namespace" {
  description = "Namespace where n8n is deployed."
  value       = kubernetes_namespace_v1.n8n.metadata[0].name
}

output "service_url" {
  description = "In-cluster n8n URL, for example for Minecraft webhooks (append /webhook/<path>)."
  value       = "http://${kubernetes_service_v1.n8n.metadata[0].name}.${kubernetes_namespace_v1.n8n.metadata[0].name}.svc.cluster.local:5678"
}

output "url" {
  description = "n8n Tailscale HTTPS URL."
  value       = local.url
}
