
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

        security_context {
          run_as_non_root     = true
          run_as_user         = 3004
          run_as_group        = 3004
          fs_group            = 3004
          supplemental_groups = [3003]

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
            value = "3004"
          }

          env {
            name  = "UMASK"
            value = "0027"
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
            run_as_group               = 3004

            capabilities {
              drop = ["ALL"]
            }
          }

          readiness_probe {
            http_get {
              path = "/api/health"
              port = 8000
            }

            initial_delay_seconds = 10
            period_seconds        = 10
          }

          liveness_probe {
            http_get {
              path = "/api/health"
              port = 8000
            }

            initial_delay_seconds = 30
            period_seconds        = 20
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
      "traefik.ingress.kubernetes.io/router.middlewares" = "traefik_coraza-waf-global@kubernetescrd"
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
