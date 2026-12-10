
resource "kubernetes_namespace" "downtify" {
  metadata {
    name = "downtify"

    labels = {
      "pod-security.kubernetes.io/enforce" = "restricted"
      "pod-security.kubernetes.io/audit"   = "restricted"
      "pod-security.kubernetes.io/warn"    = "restricted"
    }
  }
}

resource "kubernetes_persistent_volume" "downtify_music" {
  metadata {
    name = "downtify-music"
  }

  spec {
    capacity = {
      storage = "100Gi"
    }

    access_modes                     = ["ReadWriteMany"]
    persistent_volume_reclaim_policy = "Retain"
    storage_class_name               = ""

    persistent_volume_source {
      nfs {
        server    = var.storage_server_ip
        path      = var.music_path
        read_only = false
      }
    }
  }
}

resource "kubernetes_persistent_volume_claim" "downtify_music" {
  metadata {
    name      = "downtify-music"
    namespace = kubernetes_namespace.downtify.metadata[0].name
  }

  spec {
    access_modes       = ["ReadWriteMany"]
    storage_class_name = ""
    volume_name        = kubernetes_persistent_volume.downtify_music.metadata[0].name

    resources {
      requests = {
        storage = "1Gi"
      }
    }
  }
}

resource "kubernetes_persistent_volume" "downtify_data" {
  metadata {
    name = "downtify-data"
  }

  spec {
    capacity = {
      storage = "10Gi"
    }

    access_modes                     = ["ReadWriteMany"]
    persistent_volume_reclaim_policy = "Retain"
    storage_class_name               = ""

    persistent_volume_source {
      nfs {
        server    = var.storage_server_ip
        path      = var.data_path
        read_only = false
      }
    }
  }
}

resource "kubernetes_persistent_volume_claim" "downtify_data" {
  metadata {
    name      = "downtify-data"
    namespace = kubernetes_namespace.downtify.metadata[0].name
  }

  spec {
    access_modes       = ["ReadWriteMany"]
    storage_class_name = ""
    volume_name        = kubernetes_persistent_volume.downtify_data.metadata[0].name

    resources {
      requests = {
        storage = "1Gi"
      }
    }
  }
}

resource "kubernetes_deployment" "downtify" {
  metadata {
    name      = "downtify"
    namespace = kubernetes_namespace.downtify.metadata[0].name

    labels = {
      app = "downtify"
    }
  }

  spec {
    replicas = 1

    strategy {
      type = "Recreate"
    }

    selector {
      match_labels = {
        app = "downtify"
      }
    }

    template {
      metadata {
        labels = {
          app = "downtify"
        }
      }

      spec {
        automount_service_account_token = false

        # Write as UID 3004 but with the library's group (3003, "navidrome" on
        # TrueNAS). Navidrome (3002:3003) and the SMB share user (3003:3003)
        # then can read and edit what Downtify downloads. With group 3004 the
        # files were invisible to both. 3004 stays as an extra group for
        # Downtify's own data, which is owned by 3004:3004.
        security_context {
          run_as_non_root     = true
          run_as_user         = 3004
          run_as_group        = 3003
          fs_group            = 3003
          supplemental_groups = [3004]

          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name              = "downtify"
          image             = "ghcr.io/henriquesebastiao/downtify:3.15.0"
          image_pull_policy = "IfNotPresent"

          port {
            name           = "http"
            container_port = 8000
            protocol       = "TCP"
          }

          env {
            name  = "UID"
            value = "3004"
          }

          env {
            name  = "GID"
            value = "3003"
          }

          env {
            name  = "UMASK"
            value = "0007"
          }

          env {
            name  = "TZ"
            value = "Europe/Amsterdam"
          }

          env {
            name  = "DOWNTIFY_HEALTHCHECK"
            value = "0"
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            run_as_non_root            = true
            run_as_user                = 3004
            run_as_group               = 3003

            capabilities {
              drop = ["ALL"]
            }
          }

          # /api/health answers in ~3 ms, but the 1 s default timed out during
          # TrueNAS storage stalls and liveness killed the pod (exit 137). Each
          # readiness flip also makes Traefik reload and rebuild its Coraza pool.
          readiness_probe {
            http_get {
              path = "/api/health"
              port = 8000
            }

            initial_delay_seconds = 10
            period_seconds        = 10
            timeout_seconds       = 5
          }

          liveness_probe {
            http_get {
              path = "/api/health"
              port = 8000
            }

            initial_delay_seconds = 30
            period_seconds        = 20
            timeout_seconds       = 5
            failure_threshold     = 5
          }

          volume_mount {
            name       = "music"
            mount_path = "/downloads"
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
            claim_name = kubernetes_persistent_volume_claim.downtify_music.metadata[0].name
          }
        }

        volume {
          name = "data"

          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim.downtify_data.metadata[0].name
          }
        }

        volume {
          name = "tmp"

          empty_dir {
            size_limit = "256Mi"
          }
        }
      }
    }
  }

  depends_on = [
    kubernetes_persistent_volume_claim.downtify_music,
    kubernetes_persistent_volume_claim.downtify_data
  ]
}

resource "kubernetes_service" "downtify" {
  metadata {
    name      = "downtify"
    namespace = kubernetes_namespace.downtify.metadata[0].name
  }

  spec {
    selector = {
      app = "downtify"
    }

    port {
      name        = "http"
      port        = 80
      target_port = 8000
      protocol    = "TCP"
    }

    type = "ClusterIP"
  }
}

resource "kubernetes_ingress_v1" "downtify" {
  metadata {
    name      = "downtify"
    namespace = kubernetes_namespace.downtify.metadata[0].name

    annotations = {
      "traefik.ingress.kubernetes.io/router.entrypoints" = "websecure"
      "traefik.ingress.kubernetes.io/router.tls"         = "true"
      # Coraza is attached per router, not on the entrypoint: every new Ingress must include this line.
      # Downtify's own chain allows 12 requests in flight (a library page load has up to 10 API calls at once).
      "traefik.ingress.kubernetes.io/router.middlewares" = "traefik_coraza-waf-downtify@kubernetescrd"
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
              name = kubernetes_service.downtify.metadata[0].name

              port {
                number = 80
              }
            }
          }
        }
      }
    }
  }
}

# Downtify WebSocket, playback, file downloads, covers and static assets,
# without Coraza: the Coraza plugin buffers each whole response in Traefik's
# memory and cannot hand over a connection, so the WebSocket upgrade (/api/ws)
# returned 500. Covers and assets are here because the library view loads 20+
# of them at once, which an in-flight cap answered with 429s. Paths are
# from Downtify 3.15.0 (check them when upgrading):
# - /api/ws: live updates (WebSocket)
# - /downloads/...: library files played or downloaded in the web UI
# - /media/...: the same for slskd and extra library folders
# - /api/stream/file: web player audio
# - /api/v1/tracks/{id}/stream: mobile app audio
# - /api/music-video/file: music videos
# - /api/library/archive/{token}: zip download of selected files
# - /api/backups/{name}: backup download (admin)
# - /api/aurral/jobs/{id}/files/{index}: Aurral job file download
# - /cover, /playlist-cover: album and playlist art (login required)
# - /api/v1/tracks/{id}/cover: mobile app album art (login required)
# - /api/monitor/playlists/{id}/cover: monitored playlist art (login required)
# - /assets/...: the web app's own JS and CSS (public, like the page itself)
# Only GET: writes to these paths (for example POST /api/backups/restore)
# stay on the Ingress with Coraza. cloudflare-only and crowdsec-bouncer still
# apply: they are global on the websecure entrypoint.
resource "kubernetes_manifest" "downtify_stream_route" {
  manifest = {
    apiVersion = "traefik.io/v1alpha1"
    kind       = "IngressRoute"

    metadata = {
      name      = "downtify-stream"
      namespace = kubernetes_namespace.downtify.metadata[0].name
    }

    spec = {
      entryPoints = ["websecure"]

      routes = [
        {
          kind  = "Rule"
          match = "Host(`${var.hostname}`) && Method(`GET`) && (Path(`/api/ws`) || PathPrefix(`/downloads/`) || PathPrefix(`/media/`) || PathPrefix(`/assets/`) || Path(`/cover`) || Path(`/playlist-cover`) || PathRegexp(`^/api/(stream/file|v1/tracks/[^/]+/(stream|cover)|music-video/file|library/archive/[^/]+|backups/[^/]+|aurral/jobs/[^/]+/files/[^/]+|monitor/playlists/[^/]+/cover)$`))"

          # Above the Ingress router, whose priority is the length of its rule.
          priority = 1000

          services = [
            {
              name = kubernetes_service.downtify.metadata[0].name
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
    kubernetes_deployment.downtify
  ]
}
