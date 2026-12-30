
resource "helm_release" "loki" {
  name       = "loki"
  namespace  = var.namespace
  repository = "https://grafana-community.github.io/helm-charts"
  chart      = "loki"
  version    = var.chart_version

  atomic  = true
  timeout = 600
  wait    = true

  values = [
    yamlencode({
      deploymentMode   = "Monolithic"
      fullnameOverride = "loki"

      singleBinary = {
        enabled  = true
        replicas = 1

        persistence = {
          enabled      = true
          storageClass = var.storage_class_name
          size         = var.storage_size
          accessModes  = ["ReadWriteOnce"]
          whenDeleted  = "Retain"
          whenScaled   = "Retain"
        }

        podSecurityContext = {
          fsGroup             = 10001
          fsGroupChangePolicy = "OnRootMismatch"
          runAsGroup          = 10001
          runAsNonRoot        = true
          runAsUser           = 10001

          seccompProfile = {
            type = "RuntimeDefault"
          }
        }
      }

      # Disable the separate gateway; Alloy and Grafana
      # communicate directly with the Loki service.
      gateway = {
        enabled = false
      }

      # Disable separate read/write/backend components.
      read = {
        replicas = 0
      }

      write = {
        replicas = 0
      }

      backend = {
        replicas = 0
      }

      # The compactor runs inside the Monolithic Loki process.
      compactor = {
        enabled = false
      }

      # The rules sidecar is off. It watched ConfigMaps and Secrets in every
      # namespace for Loki rules, and nothing in the cluster carries its
      # label (loki_rule). Alert rules live in Grafana. With the sidecar off
      # and namespaced RBAC the chart creates no Role or ClusterRole at all.
      sidecar = {
        rules = {
          enabled = false
        }
      }

      rbac = {
        namespaced = true
      }

      loki = {
        auth_enabled = false

        readinessProbe = {
          timeoutSeconds = 5
        }

        livenessProbe = {
          timeoutSeconds = 5
        }

        commonConfig = {
          replication_factor = 1
          path_prefix        = "/var/loki"
        }

        schemaConfig = {
          configs = [
            {
              from         = "2024-04-01"
              store        = "tsdb"
              object_store = "filesystem"
              schema       = "v13"

              index = {
                prefix = "index_"
                period = "24h"
              }
            }
          ]
        }

        storage = {
          type = "filesystem"

          filesystem = {
            chunks_directory = "/var/loki/chunks"
            rules_directory  = "/var/loki/rules"
          }
        }

        limits_config = {
          retention_period = var.retention_period
        }

        compactor = {
          working_directory      = "/var/loki/compactor"
          compaction_interval    = "10m"
          retention_enabled      = true
          delete_request_store   = "filesystem"
          retention_delete_delay = "2h"
        }
      }

      # memcached caches. The chart sets request = limit = 1.2 x allocatedMemory
      # (MB), and the CPU request to allocatedCPU. Its defaults (8192 MB and
      # 500m for the chunks cache) reserved 9.6Gi and half a core while the
      # cache held about 300 MB and used under 0.01 core (measured
      # 2026-12-12). Memcached evicts the oldest entries when full.
      chunksCache = {
        allocatedMemory = 1024
        allocatedCPU    = "100m"
      }

      # Query results; it held nothing on 2026-12-12 (Grafana queries mostly
      # recent data).
      resultsCache = {
        allocatedMemory = 256
        allocatedCPU    = "100m"
      }

      test = {
        enabled = false
      }

      lokiCanary = {
        enabled = false
      }
    })
  ]
}
