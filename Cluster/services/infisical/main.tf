resource "kubernetes_namespace_v1" "infisical" {
  metadata {
    name = var.namespace

    labels = {
      "pod-security.kubernetes.io/enforce" = "baseline"
      "pod-security.kubernetes.io/audit"   = "restricted"
      "pod-security.kubernetes.io/warn"    = "restricted"
    }
  }
}

# ---------------------------------------------------------------------------
# Secrets
# ---------------------------------------------------------------------------

resource "kubernetes_secret_v1" "postgres_credentials" {
  metadata {
    name      = "infisical-postgresql-credentials"
    namespace = kubernetes_namespace_v1.infisical.metadata[0].name
  }

  type = "Opaque"

  data_wo = {
    POSTGRES_PASSWORD     = var.postgres_admin_password
    INFISICAL_DB_PASSWORD = var.postgres_password
  }

  data_wo_revision = parseint(
    substr(
      sha256(join(":", [
        var.postgres_admin_password,
        var.postgres_password
      ])),
      0,
      8
    ),
    16
  )
}

resource "kubernetes_secret_v1" "redis_credentials" {
  metadata {
    name      = "infisical-redis-credentials"
    namespace = kubernetes_namespace_v1.infisical.metadata[0].name
  }

  type = "Opaque"

  data_wo = {
    REDIS_PASSWORD = var.redis_password
  }

  data_wo_revision = parseint(
    substr(sha256(var.redis_password), 0, 8),
    16
  )
}

resource "kubernetes_secret_v1" "infisical_secrets" {
  metadata {
    name      = "infisical-secrets"
    namespace = kubernetes_namespace_v1.infisical.metadata[0].name
  }

  type = "Opaque"

  data_wo = {
    ENCRYPTION_KEY = var.encryption_key
    AUTH_SECRET    = var.auth_secret
    SITE_URL       = var.site_url

    # Outgoing email (password resets, invitations) through Gmail.
    SMTP_HOST         = "smtp.gmail.com"
    SMTP_PORT         = "587"
    SMTP_USERNAME     = var.smtp_username
    SMTP_PASSWORD     = var.smtp_password
    SMTP_FROM_ADDRESS = var.smtp_username
    SMTP_FROM_NAME    = "Infisical"
  }

  data_wo_revision = parseint(
    substr(
      sha256(join(":", [
        var.encryption_key,
        var.auth_secret,
        var.site_url,
        var.smtp_username,
        var.smtp_password
      ])),
      0,
      8
    ),
    16
  )
}
resource "kubernetes_secret_v1" "postgres_connection" {
  metadata {
    name      = "infisical-postgres-connection"
    namespace = kubernetes_namespace_v1.infisical.metadata[0].name
  }

  type = "Opaque"

  data_wo = {
    DB_CONNECTION_URI = "postgresql://infisical:${var.postgres_password}@postgresql:5432/infisical"
  }

  data_wo_revision = parseint(
    substr(sha256(var.postgres_password), 0, 8),
    16
  )
}

resource "kubernetes_secret_v1" "redis_connection" {
  metadata {
    name      = "infisical-redis-connection"
    namespace = kubernetes_namespace_v1.infisical.metadata[0].name
  }

  type = "Opaque"

  data_wo = {
    REDIS_URL = "redis://default:${var.redis_password}@redis-master:6379"
  }

  data_wo_revision = parseint(
    substr(sha256(var.redis_password), 0, 8),
    16
  )
}

# ---------------------------------------------------------------------------
# PostgreSQL initialization
# ---------------------------------------------------------------------------

resource "kubernetes_config_map_v1" "postgres_init" {
  metadata {
    name      = "infisical-postgres-init"
    namespace = kubernetes_namespace_v1.infisical.metadata[0].name
  }

  data = {
    "10-create-infisical-user.sh" = <<-EOT
      #!/bin/bash
      set -euo pipefail

      psql \
        --username "$POSTGRES_USER" \
        --dbname "$POSTGRES_DB" \
        --set=ON_ERROR_STOP=1 \
        --set=infisical_password="$INFISICAL_DB_PASSWORD" <<'SQL'

      CREATE ROLE infisical
        WITH LOGIN
        PASSWORD :'infisical_password';

      CREATE DATABASE infisical
        OWNER infisical;

      SQL
    EOT
  }
}

# ---------------------------------------------------------------------------
# PostgreSQL storage
# ---------------------------------------------------------------------------

resource "kubernetes_persistent_volume_claim_v1" "postgres_data" {
  metadata {
    name      = "infisical-postgresql-data"
    namespace = kubernetes_namespace_v1.infisical.metadata[0].name
  }

  spec {
    access_modes       = ["ReadWriteOnce"]
    storage_class_name = var.storage_class_name

    resources {
      requests = {
        storage = var.postgres_storage_size
      }
    }
  }
}

# ---------------------------------------------------------------------------
# PostgreSQL deployment
# ---------------------------------------------------------------------------

resource "kubernetes_deployment_v1" "postgres" {
  metadata {
    name      = "postgresql"
    namespace = kubernetes_namespace_v1.infisical.metadata[0].name

    labels = {
      "app.kubernetes.io/name"     = "postgresql"
      "app.kubernetes.io/instance" = "infisical"
    }
  }

  spec {
    replicas = 1

    strategy {
      type = "Recreate"
    }

    selector {
      match_labels = {
        "app.kubernetes.io/name"     = "postgresql"
        "app.kubernetes.io/instance" = "infisical"
      }
    }

    template {
      metadata {
        labels = {
          "app.kubernetes.io/name"     = "postgresql"
          "app.kubernetes.io/instance" = "infisical"
        }
      }

      spec {
        automount_service_account_token  = false
        termination_grace_period_seconds = 60

        security_context {
          run_as_user  = 999
          run_as_group = 999
          fs_group     = 999

          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        init_container {
          name  = "fix-volume-ownership"
          image = "busybox:1.37.0"

          command = ["sh", "-c"]

          args = [
            "mkdir -p /var/lib/postgresql/data/pgdata && chown 999:999 /var/lib/postgresql/data /var/lib/postgresql/data/pgdata"
          ]

          security_context {
            run_as_user                = 0
            allow_privilege_escalation = false
            read_only_root_filesystem  = true

            capabilities {
              drop = ["ALL"]
              add  = ["CHOWN"]
            }

            seccomp_profile {
              type = "RuntimeDefault"
            }
          }

          volume_mount {
            name       = "postgres-data"
            mount_path = "/var/lib/postgresql/data"
          }
        }

        container {
          name              = "postgres"
          image             = var.postgres_image
          image_pull_policy = "IfNotPresent"

          port {
            name           = "postgresql"
            container_port = 5432
            protocol       = "TCP"
          }

          env {
            name  = "POSTGRES_USER"
            value = "postgres"
          }

          env {
            name  = "POSTGRES_DB"
            value = "postgres"
          }

          env {
            name  = "PGDATA"
            value = "/var/lib/postgresql/data/pgdata"
          }

          env {
            name  = "POSTGRES_INITDB_ARGS"
            value = "--auth-host=scram-sha-256 --auth-local=trust"
          }

          env {
            name = "POSTGRES_PASSWORD"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.postgres_credentials.metadata[0].name
                key  = "POSTGRES_PASSWORD"
              }
            }
          }

          env {
            name = "INFISICAL_DB_PASSWORD"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.postgres_credentials.metadata[0].name
                key  = "INFISICAL_DB_PASSWORD"
              }
            }
          }

          resources {
            requests = {
              cpu    = "250m"
              memory = "512Mi"
            }

            limits = {
              cpu    = "1"
              memory = "1Gi"
            }
          }

          startup_probe {
            exec {
              command = [
                "pg_isready",
                "-U", "postgres",
                "-d", "postgres"
              ]
            }

            period_seconds    = 10
            timeout_seconds   = 5
            failure_threshold = 30
          }

          readiness_probe {
            exec {
              command = [
                "pg_isready",
                "-U", "postgres",
                "-d", "postgres"
              ]
            }

            period_seconds    = 10
            timeout_seconds   = 5
            failure_threshold = 3
          }

          liveness_probe {
            exec {
              command = [
                "pg_isready",
                "-U", "postgres",
                "-d", "postgres"
              ]
            }

            period_seconds    = 20
            timeout_seconds   = 5
            failure_threshold = 6
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            run_as_non_root            = true
            run_as_user                = 999
            run_as_group               = 999

            capabilities {
              drop = ["ALL"]
            }

            seccomp_profile {
              type = "RuntimeDefault"
            }
          }

          volume_mount {
            name       = "postgres-data"
            mount_path = "/var/lib/postgresql/data"
          }

          volume_mount {
            name       = "postgres-init"
            mount_path = "/docker-entrypoint-initdb.d"
            read_only  = true
          }

          volume_mount {
            name       = "postgres-run"
            mount_path = "/var/run/postgresql"
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }
        }

        volume {
          name = "postgres-data"

          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.postgres_data.metadata[0].name
          }
        }

        volume {
          name = "postgres-init"

          config_map {
            name         = kubernetes_config_map_v1.postgres_init.metadata[0].name
            default_mode = "0755"
          }
        }

        volume {
          name = "postgres-run"
          empty_dir {}
        }

        volume {
          name = "tmp"
          empty_dir {}
        }
      }
    }
  }

  depends_on = [
    kubernetes_secret_v1.postgres_credentials,
    kubernetes_config_map_v1.postgres_init,
    kubernetes_persistent_volume_claim_v1.postgres_data
  ]
}

resource "kubernetes_service_v1" "postgres" {
  metadata {
    name      = "postgresql"
    namespace = kubernetes_namespace_v1.infisical.metadata[0].name
  }

  spec {
    type = "ClusterIP"

    selector = {
      "app.kubernetes.io/name"     = "postgresql"
      "app.kubernetes.io/instance" = "infisical"
    }

    port {
      name        = "postgresql"
      port        = 5432
      target_port = 5432
      protocol    = "TCP"
    }
  }
}

# ---------------------------------------------------------------------------
# Redis storage
# ---------------------------------------------------------------------------

resource "kubernetes_persistent_volume_claim_v1" "redis_data" {
  metadata {
    name      = "infisical-redis-data"
    namespace = kubernetes_namespace_v1.infisical.metadata[0].name
  }

  spec {
    access_modes       = ["ReadWriteOnce"]
    storage_class_name = var.storage_class_name

    resources {
      requests = {
        storage = var.redis_storage_size
      }
    }
  }
}

# ---------------------------------------------------------------------------
# Redis deployment
# ---------------------------------------------------------------------------

resource "kubernetes_deployment_v1" "redis" {
  metadata {
    name      = "redis"
    namespace = kubernetes_namespace_v1.infisical.metadata[0].name

    labels = {
      "app.kubernetes.io/name"     = "redis"
      "app.kubernetes.io/instance" = "infisical"
    }
  }

  spec {
    replicas = 1

    strategy {
      type = "Recreate"
    }

    selector {
      match_labels = {
        "app.kubernetes.io/name"     = "redis"
        "app.kubernetes.io/instance" = "infisical"
      }
    }

    template {
      metadata {
        labels = {
          "app.kubernetes.io/name"     = "redis"
          "app.kubernetes.io/instance" = "infisical"
        }
      }

      spec {
        automount_service_account_token  = false
        termination_grace_period_seconds = 30

        security_context {
          run_as_user  = 999
          run_as_group = 999
          fs_group     = 999

          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        init_container {
          name  = "fix-volume-ownership"
          image = "busybox:1.37.0"

          command = ["sh", "-c"]
          args    = ["mkdir -p /data && chown 999:999 /data"]

          security_context {
            run_as_user                = 0
            allow_privilege_escalation = false
            read_only_root_filesystem  = true

            capabilities {
              drop = ["ALL"]
              add  = ["CHOWN"]
            }

            seccomp_profile {
              type = "RuntimeDefault"
            }
          }

          volume_mount {
            name       = "redis-data"
            mount_path = "/data"
          }
        }

        container {
          name              = "redis"
          image             = var.redis_image
          image_pull_policy = "IfNotPresent"

          command = ["/bin/sh", "-c"]

          args = [<<-EOT
            umask 077

            cat > /tmp/redis.conf <<EOF
            bind 0.0.0.0
            protected-mode yes
            port 6379
            requirepass $REDIS_PASSWORD
            dir /data
            appendonly yes
            appendfsync everysec
            save 900 1
            save 300 10
            save 60 10000
            maxmemory 256mb
            maxmemory-policy noeviction
            EOF

            chmod 600 /tmp/redis.conf
            exec redis-server /tmp/redis.conf
          EOT
          ]

          port {
            name           = "redis"
            container_port = 6379
            protocol       = "TCP"
          }

          env {
            name = "REDIS_PASSWORD"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.redis_credentials.metadata[0].name
                key  = "REDIS_PASSWORD"
              }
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
            tcp_socket {
              port = 6379
            }

            period_seconds  = 10
            timeout_seconds = 3
          }

          liveness_probe {
            tcp_socket {
              port = 6379
            }

            period_seconds  = 20
            timeout_seconds = 3
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            run_as_non_root            = true
            run_as_user                = 999
            run_as_group               = 999

            capabilities {
              drop = ["ALL"]
            }

            seccomp_profile {
              type = "RuntimeDefault"
            }
          }

          volume_mount {
            name       = "redis-data"
            mount_path = "/data"
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }
        }

        volume {
          name = "redis-data"

          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.redis_data.metadata[0].name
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
    kubernetes_secret_v1.redis_credentials,
    kubernetes_persistent_volume_claim_v1.redis_data
  ]
}

resource "kubernetes_service_v1" "redis" {
  metadata {
    name      = "redis-master"
    namespace = kubernetes_namespace_v1.infisical.metadata[0].name
  }

  spec {
    type = "ClusterIP"

    selector = {
      "app.kubernetes.io/name"     = "redis"
      "app.kubernetes.io/instance" = "infisical"
    }

    port {
      name        = "redis"
      port        = 6379
      target_port = 6379
      protocol    = "TCP"
    }
  }
}

# ---------------------------------------------------------------------------
# Network policies
# ---------------------------------------------------------------------------

resource "kubernetes_network_policy_v1" "postgres" {
  metadata {
    name      = "postgres-ingress"
    namespace = kubernetes_namespace_v1.infisical.metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = {
        "app.kubernetes.io/name" = "postgresql"
      }
    }

    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = var.namespace
          }
        }
      }

      ports {
        protocol = "TCP"
        port     = "5432"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "redis" {
  metadata {
    name      = "redis-ingress"
    namespace = kubernetes_namespace_v1.infisical.metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = {
        "app.kubernetes.io/name" = "redis"
      }
    }

    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = var.namespace
          }
        }
      }

      ports {
        protocol = "TCP"
        port     = "6379"
      }
    }
  }
}

# ---------------------------------------------------------------------------
# Infisical Helm release
# ---------------------------------------------------------------------------

resource "helm_release" "infisical" {
  name       = "infisical"
  repository = "https://dl.cloudsmith.io/public/infisical/helm-charts/helm/charts/"
  chart      = "infisical-standalone"
  version    = var.chart_version
  namespace  = kubernetes_namespace_v1.infisical.metadata[0].name

  create_namespace = false

  wait    = true
  atomic  = true
  timeout = 900

  values = [
    yamlencode({
      fullnameOverride = "infisical"

      infisical = {
        enabled              = true
        name                 = "infisical"
        replicaCount         = 2
        rolloutOnEveryRender = true
        kubeSecretRef        = kubernetes_secret_v1.infisical_secrets.metadata[0].name

        image = {
          repository = "infisical/infisical"
          tag        = var.infisical_image_tag
          pullPolicy = "IfNotPresent"
        }

        service = {
          type = "ClusterIP"
        }

        resources = {
          requests = {
            cpu    = "350m"
            memory = "512Mi"
          }

          limits = {
            memory = "1Gi"
          }
        }

        extraEnv = [
          {
            name = "REDIS_URL"

            valueFrom = {
              secretKeyRef = {
                name = kubernetes_secret_v1.redis_connection.metadata[0].name
                key  = "REDIS_URL"
              }
            }
          }
        ]
      }

      postgresql = {
        enabled = false

        useExistingPostgresSecret = {
          enabled = true

          existingConnectionStringSecret = {
            name = kubernetes_secret_v1.postgres_connection.metadata[0].name
            key  = "DB_CONNECTION_URI"
          }
        }
      }

      redis = {
        enabled = false
      }

      ingress = {
        enabled = false

        nginx = {
          enabled = false
        }
      }
    })
  ]

  depends_on = [
    kubernetes_secret_v1.infisical_secrets,
    kubernetes_secret_v1.postgres_connection,
    kubernetes_secret_v1.redis_connection,
    kubernetes_deployment_v1.postgres,
    kubernetes_service_v1.postgres,
    kubernetes_deployment_v1.redis,
    kubernetes_service_v1.redis,
    kubernetes_network_policy_v1.postgres,
    kubernetes_network_policy_v1.redis
  ]
}

# ---------------------------------------------------------------------------
# Tailscale-only HTTPS ingress
# ---------------------------------------------------------------------------

resource "kubernetes_ingress_v1" "infisical" {
  metadata {
    name      = "infisical"
    namespace = kubernetes_namespace_v1.infisical.metadata[0].name
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = [var.tailscale_hostname]
    }

    rule {
      host = var.tailscale_hostname

      http {
        path {
          path      = "/"
          path_type = "Prefix"

          backend {
            service {
              name = "infisical-infisical-standalone-infisical"

              port {
                number = 8080
              }
            }
          }
        }
      }
    }
  }

  depends_on = [
    helm_release.infisical
  ]
}