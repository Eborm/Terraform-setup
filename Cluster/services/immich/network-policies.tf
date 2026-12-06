# Network policies for Immich.
#
# Allowed flows:
#   traefik            -> immich-server:2283
#   immich-server      -> immich-postgres:5432
#   immich-server      -> immich-valkey:6379
#   immich-server      -> immich-machine-learning:3003
#   immich-server      -> internet:443 (version checks)
#   machine-learning   -> internet:443 (model downloads from Hugging Face)
#
# Everything else is denied, including:
#   * other namespaces reaching Postgres, Valkey (no password) or the ML API
#   * Immich pods reaching the LAN, TrueNAS or the Kubernetes API

locals {
  immich_pods = {
    server   = { "app.kubernetes.io/name" = "immich-server" }
    postgres = { "app.kubernetes.io/name" = "immich-postgres" }
    valkey   = { "app.kubernetes.io/name" = "immich-valkey" }
    ml       = { "app.kubernetes.io/name" = "immich-machine-learning" }
  }
}

module "network_policy" {
  source    = "../../security/app-network-policy"
  namespace = kubernetes_namespace_v1.immich.metadata[0].name

  ingress = [
    {
      name       = "server-from-traefik"
      port       = 2283
      pod_labels = local.immich_pods.server
    },
    {
      name            = "postgres-from-server"
      port            = 5432
      pod_labels      = local.immich_pods.postgres
      from_namespace  = kubernetes_namespace_v1.immich.metadata[0].name
      from_pod_labels = local.immich_pods.server
    },
    {
      name            = "valkey-from-server"
      port            = 6379
      pod_labels      = local.immich_pods.valkey
      from_namespace  = kubernetes_namespace_v1.immich.metadata[0].name
      from_pod_labels = local.immich_pods.server
    },
    {
      name            = "ml-from-server"
      port            = 3003
      pod_labels      = local.immich_pods.ml
      from_namespace  = kubernetes_namespace_v1.immich.metadata[0].name
      from_pod_labels = local.immich_pods.server
    },
  ]

  internet_egress = [
    {
      name       = "server"
      pod_labels = local.immich_pods.server
    },
    {
      name       = "machine-learning"
      pod_labels = local.immich_pods.ml
    },
  ]
}