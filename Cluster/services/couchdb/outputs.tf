output "namespace" {
  description = "Namespace where CouchDB is deployed."
  value       = kubernetes_namespace_v1.couchdb.metadata[0].name
}

output "url" {
  description = "CouchDB Tailscale HTTPS URL: the LiveSync server URI. Fauxton is at /_utils."
  value       = local.url
}

output "database" {
  description = "Database that LiveSync syncs to."
  value       = var.database
}
