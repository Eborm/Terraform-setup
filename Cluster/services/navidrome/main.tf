
resource "kubernetes_namespace_v1" "navidrome" {
  metadata {
    name = "navidrome"

    labels = {
      "pod-security.kubernetes.io/enforce" = "restricted"
      "pod-security.kubernetes.io/audit"   = "restricted"
      "pod-security.kubernetes.io/warn"    = "restricted"
    }
  }
}

# Existing TrueNAS music dataset - read-only
resource "kubernetes_persistent_volume_v1" "navidrome_music" {
  metadata {
    name = "navidrome-music"
  }

  spec {
    capacity = {
      storage = "100Gi"
    }

    access_modes                     = ["ReadOnlyMany"]
    persistent_volume_reclaim_policy = "Retain"
    storage_class_name               = ""

    mount_options = ["nfsvers=4.1"]

    persistent_volume_source {
      nfs {
        server    = var.storage_server_ip
        path      = var.navidrome_music_path
        read_only = true
      }
    }
  }
}

# Existing TrueNAS application-data dataset - read/write
resource "kubernetes_persistent_volume_v1" "navidrome_data" {
  metadata {
    name = "navidrome-data"
  }

  spec {
    capacity = {
      storage = "100Gi"
    }

    access_modes                     = ["ReadWriteMany"]
    persistent_volume_reclaim_policy = "Retain"
    storage_class_name               = ""

    mount_options = ["nfsvers=4.1"]

    persistent_volume_source {
      nfs {
        server = var.storage_server_ip
        path   = var.navidrome_data_path
      }
    }
  }
}

resource "kubernetes_persistent_volume_claim_v1" "music" {
  metadata {
    name      = "navidrome-music"
    namespace = kubernetes_namespace_v1.navidrome.metadata[0].name
  }

  spec {
    access_modes       = ["ReadOnlyMany"]
    storage_class_name = ""
    volume_name        = kubernetes_persistent_volume_v1.navidrome_music.metadata[0].name

    resources {
      requests = {
        storage = "1Gi"
      }
    }
  }
}

resource "kubernetes_persistent_volume_claim_v1" "data" {
  metadata {
    name      = "navidrome-data"
    namespace = kubernetes_namespace_v1.navidrome.metadata[0].name
  }

  spec {
    access_modes       = ["ReadWriteMany"]
    storage_class_name = ""
    volume_name        = kubernetes_persistent_volume_v1.navidrome_data.metadata[0].name

    resources {
      requests = {
        storage = "1Gi"
      }
    }
  }
}

resource "kubernetes_deployment_v1" "navidrome" {
  metadata {
    name      = "navidrome"
    namespace = kubernetes_namespace_v1.navidrome.metadata[0].name

    labels = {
      "app.kubernetes.io/name" = "navidrome"
    }
  }

  spec {
    replicas = 1

    strategy {
      type = "Recreate"
    }

    selector {
      match_labels = {
        "app.kubernetes.io/name" = "navidrome"
      }
    }

    template {
      metadata {
        labels = {
          "app.kubernetes.io/name" = "navidrome"
        }
      }

      spec {
        automount_service_account_token  = false
        termination_grace_period_seconds = 30

        security_context {
          run_as_non_root = true
          run_as_user     = var.uid
          run_as_group    = var.gid

          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name  = "navidrome"
          image = "deluan/navidrome:0.64.2"

          image_pull_policy = "IfNotPresent"

          port {
            name           = "http"
            container_port = 4533
            protocol       = "TCP"
          }

          env {
            name  = "ND_MUSICFOLDER"
            value = "/music"
          }

          env {
            name  = "ND_DATAFOLDER"
            value = "/data"
          }

          env {
            name  = "ND_LOGLEVEL"
            value = "info"
          }

          env {
            name  = "TZ"
            value = "Europe/Amsterdam"
          }

          resources {
            requests = {
              cpu    = "100m"
              memory = "256Mi"
            }

            limits = {
              cpu    = "1000m"
              memory = "1Gi"
            }
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            run_as_non_root            = true
            run_as_user                = var.uid
            run_as_group               = var.gid

            capabilities {
              drop = ["ALL"]
            }
          }

          startup_probe {
            tcp_socket {
              port = 4533
            }

            period_seconds    = 5
            timeout_seconds   = 5
            failure_threshold = 30
          }

          readiness_probe {
            tcp_socket {
              port = 4533
            }

            period_seconds  = 10
            timeout_seconds = 3
          }

          liveness_probe {
            tcp_socket {
              port = 4533
            }

            period_seconds        = 20
            timeout_seconds       = 3
            initial_delay_seconds = 20
          }

          volume_mount {
            name       = "music"
            mount_path = "/music"
            read_only  = true
          }

          volume_mount {
            name       = "data"
            mount_path = "/data"
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }
        }

        volume {
          name = "music"

          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.music.metadata[0].name
            read_only  = true
          }
        }

        volume {
          name = "data"

          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.data.metadata[0].name
          }
        }

        volume {
          name = "tmp"

          empty_dir {}
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "navidrome" {
  metadata {
    name      = "navidrome"
    namespace = kubernetes_namespace_v1.navidrome.metadata[0].name
  }

  spec {
    type = "ClusterIP"

    selector = {
      "app.kubernetes.io/name" = "navidrome"
    }

    port {
      name        = "http"
      port        = 80
      target_port = 4533
      protocol    = "TCP"
    }
  }
}

resource "kubernetes_ingress_v1" "navidrome" {
  metadata {
    name      = "navidrome"
    namespace = kubernetes_namespace_v1.navidrome.metadata[0].name

    annotations = {
      "traefik.ingress.kubernetes.io/router.entrypoints" = "websecure"
      "traefik.ingress.kubernetes.io/router.tls"         = "true"
      # Coraza is attached per router, not on the entrypoint: every new Ingress must include this line.
      # The busy variant allows 8 requests in flight instead of 5 (clients load several things at once).
      "traefik.ingress.kubernetes.io/router.middlewares" = "traefik_coraza-waf-busy@kubernetescrd"
    }
  }

  spec {
    ingress_class_name = "traefik"

    rule {
      host = var.hostname

      http {
        path {
          path      = "/"
          path_type = "Prefix"

          backend {
            service {
              name = kubernetes_service_v1.navidrome.metadata[0].name

              port {
                number = 80
              }
            }
          }
        }
      }
    }
  }

  depends_on = [
    kubernetes_deployment_v1.navidrome
  ]
}

# Navidrome streaming routes, without Coraza: the Coraza plugin makes Traefik
# buffer each whole response in memory before sending it. Subsonic clients
# call these with or without the .view suffix. cloudflare-only and
# crowdsec-bouncer still apply: they are global on the websecure entrypoint.
resource "kubernetes_manifest" "navidrome_stream_route" {
  manifest = {
    apiVersion = "traefik.io/v1alpha1"
    kind       = "IngressRoute"

    metadata = {
      name      = "navidrome-stream"
      namespace = kubernetes_namespace_v1.navidrome.metadata[0].name
    }

    spec = {
      entryPoints = ["websecure"]

      routes = [
        {
          kind  = "Rule"
          match = "Host(`${var.hostname}`) && PathRegexp(`^/rest/(stream|download|getCoverArt)(\\.view)?$`)"

          # Above the Ingress router, whose priority is the length of its rule.
          priority = 1000

          services = [
            {
              name = kubernetes_service_v1.navidrome.metadata[0].name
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
    kubernetes_deployment_v1.navidrome
  ]
}
