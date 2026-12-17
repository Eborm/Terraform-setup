output "namespace" {
  description = "Namespace where the Minecraft server is deployed."
  value       = kubernetes_namespace_v1.minecraft.metadata[0].name
}
