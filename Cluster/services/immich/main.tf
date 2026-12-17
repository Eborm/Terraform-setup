resource "kubernetes_namespace_v1" "immich" {
  metadata {
    name = "immich"

    labels = {
      "pod-security.kubernetes.io/enforce" = "restricted"
      "pod-security.kubernetes.io/audit"   = "restricted"
      "pod-security.kubernetes.io/warn"    = "restricted"
    }
  }
}

# Database credentials
resource "kubernetes_secret_v1" "immich_database" {
  metadata {
    name      = "immich-database"
    namespace = kubernetes_namespace_v1.immich.metadata[0].name
  }

  type = "Opaque"

  data_wo = {
    "password" = var.db_password
  }

  data_wo_revision = parseint(
    substr(sha256(var.db_password), 0, 8),
    16
  )
}

# Existing TrueNAS media dataset
resource "kubernetes_persistent_volume_v1" "immich_media" {
  metadata {
    name = "immich-media"
  }

  spec {
    capacity = {
      storage = "1Ti"
    }

    access_modes                     = ["ReadWriteMany"]
    persistent_volume_reclaim_policy = "Retain"
    storage_class_name               = ""

    mount_options = ["nfsvers=4.1"]

    persistent_volume_source {
      nfs {
        server = var.storage_server_ip
        path   = var.immich_media_path
      }
    }
  }
}

# Existing TrueNAS PostgreSQL dataset
resource "kubernetes_persistent_volume_v1" "immich_postgres" {
  metadata {
    name = "immich-postgres"
  }

  spec {
    capacity = {
      storage = "100Gi"
    }

    access_modes                     = ["ReadWriteOnce"]
    persistent_volume_reclaim_policy = "Retain"
    storage_class_name               = ""

    mount_options = ["nfsvers=4.1"]

    persistent_volume_source {
      nfs {
        server = var.storage_server_ip
        path   = var.immich_postgres_path
      }
    }
  }
}

# PostgreSQL on an iSCSI volume from TrueNAS (see var.postgres_on_iscsi).
# Immich does not support its database on a network share like NFS; iSCSI is a
# block device that the node formats and mounts like a local disk.
resource "kubernetes_persistent_volume_claim_v1" "immich_postgres_iscsi" {
  count = var.postgres_on_iscsi ? 1 : 0

  metadata {
    name      = "immich-postgres-iscsi"
    namespace = kubernetes_namespace_v1.immich.metadata[0].name
  }

  spec {
    access_modes       = ["ReadWriteOnce"]
    storage_class_name = "truenas-iscsi"

    resources {
      requests = {
        storage = var.postgres_iscsi_size
      }
    }
  }
}

resource "kubernetes_persistent_volume_claim_v1" "immich_media" {
  metadata {
    name      = "immich-media"
    namespace = kubernetes_namespace_v1.immich.metadata[0].name
  }

  spec {
    access_modes       = ["ReadWriteMany"]
    storage_class_name = ""
    volume_name        = kubernetes_persistent_volume_v1.immich_media.metadata[0].name

    resources {
      requests = {
        storage = "1Ti"
      }
    }
  }
}

resource "kubernetes_persistent_volume_claim_v1" "immich_postgres" {
  metadata {
    name      = "immich-postgres"
    namespace = kubernetes_namespace_v1.immich.metadata[0].name
  }

  spec {
    access_modes       = ["ReadWriteOnce"]
    storage_class_name = ""
    volume_name        = kubernetes_persistent_volume_v1.immich_postgres.metadata[0].name

    resources {
      requests = {
        storage = "100Gi"
      }
    }
  }
}

# PostgreSQL
resource "kubernetes_deployment_v1" "immich_postgres" {
  metadata {
    name      = "immich-postgres"
    namespace = kubernetes_namespace_v1.immich.metadata[0].name

    labels = {
      "app.kubernetes.io/name" = "immich-postgres"
    }
  }

  spec {
    replicas = 1

    strategy {
      type = "Recreate"
    }

    selector {
      match_labels = {
        "app.kubernetes.io/name" = "immich-postgres"
      }
    }

    template {
      metadata {
        labels = {
          "app.kubernetes.io/name" = "immich-postgres"
        }
      }

      spec {
        automount_service_account_token = false

        security_context {
          run_as_non_root = true
          run_as_user     = var.uid
          run_as_group    = var.gid

          # Gives the iSCSI volume to this group. NFS ignores fsGroup, so this
          # is harmless while the data is still on NFS.
          fs_group               = var.gid
          fs_group_change_policy = "OnRootMismatch"

          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name = "postgres"

          image = "ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0@sha256:bcf63357191b76a916ae5eb93464d65c07511da41e3bf7a8416db519b40b1c23"

          image_pull_policy = "IfNotPresent"

          port {
            name           = "postgres"
            container_port = 5432
            protocol       = "TCP"
          }

          env {
            name  = "POSTGRES_USER"
            value = "immich"
          }

          env {
            name  = "POSTGRES_DB"
            value = "immich"
          }

          env {
            name = "POSTGRES_PASSWORD"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.immich_database.metadata[0].name
                key  = "password"
              }
            }
          }

          env {
            name  = "POSTGRES_INITDB_ARGS"
            value = "--data-checksums"
          }

          # An ext4 volume has a lost+found directory in its root, and initdb
          # needs an empty directory, so the data goes in a subdirectory. The NFS
          # volume keeps its original layout (data at the volume root).
          dynamic "env" {
            for_each = var.postgres_on_iscsi ? ["pgdata"] : []

            content {
              name  = "PGDATA"
              value = "/var/lib/postgresql/data/pgdata"
            }
          }

          resources {
            requests = {
              cpu    = "250m"
              memory = "1Gi"
            }

            limits = {
              cpu    = "1000m"
              memory = "4Gi"
            }
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = false
            run_as_non_root            = true
            run_as_user                = var.uid
            run_as_group               = var.gid

            capabilities {
              drop = ["ALL"]
            }
          }

          readiness_probe {
            exec {
              command = [
                "pg_isready",
                "-U", "immich",
                "-d", "immich"
              ]
            }

            initial_delay_seconds = 10
            period_seconds        = 10
            timeout_seconds       = 5
            failure_threshold     = 6
          }

          liveness_probe {
            exec {
              command = [
                "pg_isready",
                "-U", "immich",
                "-d", "immich"
              ]
            }

            initial_delay_seconds = 30
            period_seconds        = 20
            timeout_seconds       = 5
            failure_threshold     = 6
          }

          volume_mount {
            name       = "postgres"
            mount_path = "/var/lib/postgresql/data"
          }
        }

        volume {
          name = "postgres"

          persistent_volume_claim {
            claim_name = (
              var.postgres_on_iscsi
              ? kubernetes_persistent_volume_claim_v1.immich_postgres_iscsi[0].metadata[0].name
              : kubernetes_persistent_volume_claim_v1.immich_postgres.metadata[0].name
            )
          }
        }
      }
    }
  }

  depends_on = [
    kubernetes_secret_v1.immich_database,
    kubernetes_persistent_volume_claim_v1.immich_postgres,
    kubernetes_persistent_volume_claim_v1.immich_postgres_iscsi
  ]
}

resource "kubernetes_service_v1" "immich_postgres" {
  metadata {
    name      = "immich-postgres"
    namespace = kubernetes_namespace_v1.immich.metadata[0].name
  }

  spec {
    type = "ClusterIP"

    selector = {
      "app.kubernetes.io/name" = "immich-postgres"
    }

    port {
      name        = "postgres"
      port        = 5432
      target_port = 5432
    }
  }
}

# Valkey - Immich cache
resource "kubernetes_deployment_v1" "immich_valkey" {
  metadata {
    name      = "immich-valkey"
    namespace = kubernetes_namespace_v1.immich.metadata[0].name

    labels = {
      "app.kubernetes.io/name" = "immich-valkey"
    }
  }

  spec {
    replicas = 1

    selector {
      match_labels = {
        "app.kubernetes.io/name" = "immich-valkey"
      }
    }

    template {
      metadata {
        labels = {
          "app.kubernetes.io/name" = "immich-valkey"
        }
      }

      spec {
        automount_service_account_token = false

        security_context {
          run_as_non_root = true
          run_as_user     = var.uid
          run_as_group    = var.gid

          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name  = "valkey"
          image = "docker.io/valkey/valkey:9@sha256:3add1a336a920ea54770a001ab6feb3da5fceea96a40373a3a2cd469b815f0b7"

          args = ["--save", "", "--appendonly", "no"]

          port {
            name           = "redis"
            container_port = 6379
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

          resources {
            requests = {
              cpu    = "50m"
              memory = "128Mi"
            }

            limits = {
              cpu    = "500m"
              memory = "512Mi"
            }
          }

          readiness_probe {
            exec {
              command = ["valkey-cli", "ping"]
            }

            period_seconds  = 10
            timeout_seconds = 5
          }

          liveness_probe {
            exec {
              command = ["valkey-cli", "ping"]
            }

            period_seconds  = 20
            timeout_seconds = 5
          }

          volume_mount {
            name       = "data"
            mount_path = "/data"
          }
        }

        volume {
          name = "data"

          empty_dir {
            size_limit = "256Mi"
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "immich_valkey" {
  metadata {
    name      = "immich-valkey"
    namespace = kubernetes_namespace_v1.immich.metadata[0].name
  }

  spec {
    type = "ClusterIP"

    selector = {
      "app.kubernetes.io/name" = "immich-valkey"
    }

    port {
      name        = "redis"
      port        = 6379
      target_port = 6379
    }
  }
}

# Immich server
resource "kubernetes_deployment_v1" "immich_server" {
  metadata {
    name      = "immich-server"
    namespace = kubernetes_namespace_v1.immich.metadata[0].name

    labels = {
      "app.kubernetes.io/name" = "immich-server"
    }
  }

  spec {
    replicas = 1

    strategy {
      type = "Recreate"
    }

    selector {
      match_labels = {
        "app.kubernetes.io/name" = "immich-server"
      }
    }

    template {
      metadata {
        labels = {
          "app.kubernetes.io/name" = "immich-server"
        }
      }

      spec {
        automount_service_account_token = false

        security_context {
          run_as_non_root = true
          run_as_user     = var.uid
          run_as_group    = var.gid

          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name  = "immich-server"
          image = "ghcr.io/immich-app/immich-server:${var.immich_version}"

          image_pull_policy = "IfNotPresent"

          port {
            name           = "http"
            container_port = 2283
            protocol       = "TCP"
          }

          env {
            name  = "DB_HOSTNAME"
            value = "immich-postgres"
          }

          env {
            name  = "DB_PORT"
            value = "5432"
          }

          env {
            name  = "DB_USERNAME"
            value = "immich"
          }

          env {
            name  = "DB_DATABASE_NAME"
            value = "immich"
          }

          env {
            name = "DB_PASSWORD"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.immich_database.metadata[0].name
                key  = "password"
              }
            }
          }

          env {
            name  = "REDIS_HOSTNAME"
            value = "immich-valkey"
          }

          env {
            name  = "REDIS_PORT"
            value = "6379"
          }

          env {
            name  = "TZ"
            value = "Europe/Amsterdam"
          }

          resources {
            requests = {
              cpu    = "250m"
              memory = "1Gi"
            }

            limits = {
              cpu    = "1500m"
              memory = "4Gi"
            }
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = false
            run_as_non_root            = true
            run_as_user                = var.uid
            run_as_group               = var.gid

            capabilities {
              drop = ["ALL"]
            }
          }

          readiness_probe {
            http_get {
              path = "/api/server/ping"
              port = 2283
            }

            period_seconds  = 10
            timeout_seconds = 5
          }

          liveness_probe {
            http_get {
              path = "/api/server/ping"
              port = 2283
            }

            period_seconds  = 20
            timeout_seconds = 5
          }

          volume_mount {
            name       = "media"
            mount_path = "/data"
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }
        }

        volume {
          name = "media"

          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.immich_media.metadata[0].name
          }
        }

        volume {
          name = "tmp"

          empty_dir {}
        }
      }
    }
  }

  depends_on = [
    kubernetes_deployment_v1.immich_postgres,
    kubernetes_deployment_v1.immich_valkey,
    kubernetes_persistent_volume_claim_v1.immich_media
  ]

  # `kubectl rollout restart` sets this annotation. Ignoring it means a
  # manual restart causes no drift and no second restart on the next apply.
  lifecycle {
    ignore_changes = [
      spec[0].template[0].metadata[0].annotations["kubectl.kubernetes.io/restartedAt"],
    ]
  }
}

# Immich machine learning
resource "kubernetes_deployment_v1" "immich_machine_learning" {
  metadata {
    name      = "immich-machine-learning"
    namespace = kubernetes_namespace_v1.immich.metadata[0].name

    labels = {
      "app.kubernetes.io/name" = "immich-machine-learning"
    }
  }

  spec {
    replicas = 1

    selector {
      match_labels = {
        "app.kubernetes.io/name" = "immich-machine-learning"
      }
    }

    template {
      metadata {
        labels = {
          "app.kubernetes.io/name" = "immich-machine-learning"
        }
      }

      spec {
        automount_service_account_token = false

        security_context {
          run_as_non_root = true
          run_as_user     = var.uid
          run_as_group    = var.gid

          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name  = "machine-learning"
          image = "ghcr.io/immich-app/immich-machine-learning:${var.immich_version}"

          image_pull_policy = "IfNotPresent"

          port {
            name           = "http"
            container_port = 3003
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = false
            run_as_non_root            = true
            run_as_user                = var.uid
            run_as_group               = var.gid

            capabilities {
              drop = ["ALL"]
            }
          }

          resources {
            requests = {
              cpu    = "250m"
              memory = "1Gi"
            }

            limits = {
              cpu    = "1500m"
              memory = "4Gi"
            }
          }

          volume_mount {
            name       = "model-cache"
            mount_path = "/cache"
          }
        }

        volume {
          name = "model-cache"

          empty_dir {
            size_limit = "10Gi"
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "immich_server" {
  metadata {
    name      = "immich-server"
    namespace = kubernetes_namespace_v1.immich.metadata[0].name
  }

  spec {
    type = "ClusterIP"

    selector = {
      "app.kubernetes.io/name" = "immich-server"
    }

    port {
      name        = "http"
      port        = 2283
      target_port = 2283
    }
  }
}

resource "kubernetes_ingress_v1" "immich" {
  metadata {
    name      = "immich"
    namespace = kubernetes_namespace_v1.immich.metadata[0].name

    annotations = {
      "traefik.ingress.kubernetes.io/router.entrypoints" = "websecure"
      "traefik.ingress.kubernetes.io/router.tls"         = "true"
      # Coraza is attached per router, not on the entrypoint: every new Ingress must include this line.
      "traefik.ingress.kubernetes.io/router.middlewares" = "traefik_coraza-waf-immich@kubernetescrd"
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
              name = kubernetes_service_v1.immich_server.metadata[0].name

              port {
                number = 2283
              }
            }
          }
        }
      }
    }
  }

  depends_on = [
    kubernetes_deployment_v1.immich_server
  ]
}

#Immich machine learning service
resource "kubernetes_service_v1" "immich_machine_learning" {
  metadata {
    name      = "immich-machine-learning"
    namespace = kubernetes_namespace_v1.immich.metadata[0].name
  }

  spec {
    selector = {
      "app.kubernetes.io/name" = "immich-machine-learning"
    }

    port {
      name        = "http"
      port        = 3003
      target_port = 3003
      protocol    = "TCP"
    }

    type = "ClusterIP"
  }
}

# Immich media and WebSocket routes, without Coraza. The Coraza plugin makes
# Traefik buffer each whole response in memory (video previews pushed it past
# 9 GiB) and cannot hand over a connection for a WebSocket upgrade
# (/api/socket.io returned 500). Profile and face images are here because a
# page loads many at once, which the in-flight cap answered with 429s; Immich
# still requires a login for them. cloudflare-only and crowdsec-bouncer still
# apply: they are global on the websecure entrypoint. Paths are from
# Immich v3.4.2; check them when upgrading Immich.
resource "kubernetes_manifest" "immich_media_route" {
  manifest = {
    apiVersion = "traefik.io/v1alpha1"
    kind       = "IngressRoute"

    metadata = {
      name      = "immich-media"
      namespace = kubernetes_namespace_v1.immich.metadata[0].name
    }

    spec = {
      entryPoints = ["websecure"]

      routes = [
        {
          kind = "Rule"
          match = join(" || ", [
            "Host(`${var.hostname}`) && PathRegexp(`^/api/assets/[^/]+/(original|thumbnail|video/playback|video/stream/.+)$`)",
            "Host(`${var.hostname}`) && Path(`/api/download/archive`)",
            "Host(`${var.hostname}`) && PathPrefix(`/api/socket.io/`)",
            "Host(`${var.hostname}`) && Method(`GET`) && PathRegexp(`^/api/(users/[^/]+/profile-image|people/[^/]+/thumbnail)$`)",
          ])

          # Above the Ingress router, whose priority is the length of its rule.
          priority = 1000

          services = [
            {
              name = kubernetes_service_v1.immich_server.metadata[0].name
              port = 2283
            },
          ]
        },
      ]

      # Same default certificate as the Ingress.
      tls = {}
    }
  }

  depends_on = [
    kubernetes_deployment_v1.immich_server
  ]
}

# Immich's static web app files, without Coraza. A full page load fetches
# 120+ of these at once, which the in-flight cap answered with 429s, leaving
# the page stuck loading (2026-12-15). All are public by design: Immich serves
# them without a login, because the login page needs them too.
# - /_app/immutable/...: the web app's JS, CSS, fonts and images. The pattern
#   allows one file name with a known extension and no further slash.
# - /_app/version.json: polled by open tabs to detect a new version
# - /custom.css: the custom CSS from the admin settings
# - service worker, manifest, icons and loading skeletons
# Only GET. The page itself and all of /api stay on the Ingress with Coraza.
# cloudflare-only and crowdsec-bouncer still apply: they are global on the
# websecure entrypoint. Paths are from Immich v3.4.2; check them when
# upgrading Immich.
resource "kubernetes_manifest" "immich_static_route" {
  manifest = {
    apiVersion = "traefik.io/v1alpha1"
    kind       = "IngressRoute"

    metadata = {
      name      = "immich-static"
      namespace = kubernetes_namespace_v1.immich.metadata[0].name
    }

    spec = {
      entryPoints = ["websecure"]

      routes = [
        {
          kind  = "Rule"
          match = "Host(`${var.hostname}`) && Method(`GET`) && (PathRegexp(`^/_app/immutable/(assets|chunks|entry|nodes|workers)/[A-Za-z0-9_.-]+[.](js|css|ttf|woff2|svg|png|jpg|webp|avif)$`) || PathRegexp(`^/(_app/version[.]json|custom[.]css|service-worker[.]js|manifest[.]json|favicon[.]ico|icon[.]svg|apple-icon-180[.]png|manifest-icon-(192|512)[.]maskable[.]png|(dark|light)_skeleton[.]png)$`))"

          # Above the Ingress router, whose priority is the length of its rule.
          priority = 1000

          services = [
            {
              name = kubernetes_service_v1.immich_server.metadata[0].name
              port = 2283
            },
          ]
        },
      ]

      # Same default certificate as the Ingress.
      tls = {}
    }
  }
}