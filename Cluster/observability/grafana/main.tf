resource "kubernetes_secret_v1" "grafana_admin" {
  metadata {
    name      = "grafana-admin"
    namespace = var.namespace
  }

  type = "Opaque"

  data_wo = {
    "admin-user"     = "admin"
    "admin-password" = var.admin_password
  }

  data_wo_revision = parseint(
    substr(sha256(var.admin_password), 0, 8),
    16
  )
}

resource "helm_release" "grafana" {
  name       = "grafana"
  repository = "https://grafana-community.github.io/helm-charts"
  chart      = "grafana"
  version    = var.chart_version

  namespace        = var.namespace
  create_namespace = false

  wait    = true
  atomic  = true
  timeout = 600

  values = [
    yamlencode({
      admin = {
        existingSecret = kubernetes_secret_v1.grafana_admin.metadata[0].name
        userKey        = "admin-user"
        passwordKey    = "admin-password"
      }

      sidecar = {
        dashboards = {
          enabled         = true
          SCProvider      = true
          label           = "grafana_dashboard"
          labelValue      = "1"
          searchNamespace = var.namespace
          watchMethod     = "WATCH"
          resource        = "configmap"

          provider = {
            name                      = "terraform-dashboards"
            orgid                     = 1
            folder                    = "Kubernetes"
            type                      = "file"
            disableDelete             = false
            allowUiUpdates            = false
            foldersFromFilesStructure = false
          }
        }
      }

      replicas = 1

      # Restart Grafana when the alert provisioning configuration changes.
      podAnnotations = {
        "checksum/alerting-config" = sha256(local.grafana_alerting_provisioning)
      }

      extraConfigmapMounts = [
        {
          name      = "grafana-alerting"
          mountPath = "/etc/grafana/provisioning/alerting"
          configMap = kubernetes_config_map_v1.grafana_alerting.metadata[0].name
          readOnly  = true
        }
      ]

      deploymentStrategy = {
        type = "Recreate"
      }

      persistence = {
        enabled       = true
        type          = "pvc"
        existingClaim = kubernetes_persistent_volume_claim_v1.grafana_data_iscsi.metadata[0].name
      }

      initChownData = {
        enabled = false
      }

      ingress = {
        enabled          = true
        ingressClassName = "traefik"

        annotations = {
          "traefik.ingress.kubernetes.io/router.entrypoints" = "websecure"
          "traefik.ingress.kubernetes.io/router.tls"         = "true"
          # Coraza is attached per router, not on the entrypoint: every new Ingress must include this line.
          # The busy variant allows 8 requests in flight instead of 5 (dashboards send many queries at once).
          "traefik.ingress.kubernetes.io/router.middlewares" = "traefik_coraza-waf-grafana@kubernetescrd"
        }

        hosts    = [var.hostname]
        path     = "/"
        pathType = "Prefix"
      }

      "grafana.ini" = {
        server = {
          domain   = var.hostname
          root_url = "https://${var.hostname}"
        }

        # Readers and the writer no longer block each other. Only safe on a
        # local filesystem: set this to false before moving back to NFS.
        database = {
          wal = true
        }
      }

      datasources = {
        "datasources.yaml" = {
          apiVersion = 1

          datasources = [
            {
              name      = "Prometheus"
              type      = "prometheus"
              access    = "proxy"
              url       = "http://prometheus.monitoring.svc.cluster.local:9090"
              uid       = "PBFA97CFB590B2093"
              isDefault = true
              editable  = false
            },
            {
              name      = "Loki"
              type      = "loki"
              access    = "proxy"
              url       = "http://loki.monitoring.svc.cluster.local:3100"
              uid       = "loki"
              isDefault = false
              editable  = false
            }
          ]
        }
      }

      # Readiness timed out at the chart's 1s default while Grafana waited on
      # SQLite over NFS (2026-12-12). Liveness keeps the chart's 30s.
      readinessProbe = {
        timeoutSeconds = 5
      }

      resources = {
        requests = {
          cpu    = "100m"
          memory = "384Mi"
        }

        limits = {
          memory = "1Gi"
        }
      }
    })
  ]

  depends_on = [
    kubernetes_secret_v1.grafana_admin
  ]
}

# SQLite needs reliable file locking and fsync, so the data lives on an iSCSI
# block volume, not on NFS. The StorageClass keeps the volume (Retain).
resource "kubernetes_persistent_volume_claim_v1" "grafana_data_iscsi" {
  metadata {
    name      = "grafana-data-iscsi"
    namespace = var.namespace
  }

  spec {
    access_modes       = ["ReadWriteOnce"]
    storage_class_name = var.storage_class_name

    resources {
      requests = {
        storage = var.storage_size
      }
    }
  }
}

# Old NFS volume, kept as a backup after the move to iSCSI. Grafana no longer
# uses it. Delete after 2026-12-31 (docs/operations.md, Follow-ups).
resource "kubernetes_persistent_volume_claim_v1" "grafana_data" {
  metadata {
    name      = "grafana-data"
    namespace = var.namespace
  }

  spec {
    access_modes = ["ReadWriteMany"]

    storage_class_name = "truenas-nfs"

    resources {
      requests = {
        storage = "5Gi"
      }
    }
  }
}

# Grafana Live WebSocket route, without Coraza: the Coraza plugin's buffering
# response writer cannot hand over a connection for a WebSocket upgrade, so
# /api/live/ws returned 500. cloudflare-only and crowdsec-bouncer still apply:
# they are global on the websecure entrypoint.
resource "kubernetes_manifest" "grafana_live_route" {
  manifest = {
    apiVersion = "traefik.io/v1alpha1"
    kind       = "IngressRoute"

    metadata = {
      name      = "grafana-live"
      namespace = var.namespace
    }

    spec = {
      entryPoints = ["websecure"]

      routes = [
        {
          kind  = "Rule"
          match = "Host(`${var.hostname}`) && PathPrefix(`/api/live/`)"

          # Above the Ingress router, whose priority is the length of its rule.
          priority = 1000

          services = [
            {
              # Service created by the Grafana Helm chart.
              name = "grafana"
              port = 80
            },
          ]
        },
      ]

      # Same default certificate as the Ingress.
      tls = {}
    }
  }

  depends_on = [
    helm_release.grafana
  ]
}