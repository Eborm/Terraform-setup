# n8n workflow automation.
#
# Reachable only on the tailnet (Tailscale ingress, like Infisical). There is
# no public route for the editor, the REST API or webhooks. Inside the cluster
# the Minecraft namespace may call webhooks on the ClusterIP Service (5678);
# see module.netpol_n8n in network-policies.tf.
#
# Code nodes run in a task runner sidecar (external mode, the mode n8n
# recommends for production), not in the n8n process.

locals {
  labels = {
    "app.kubernetes.io/name" = "n8n"
  }

  host = "${var.tailscale_hostname}.${var.tailnet_domain}"
  url  = "https://${local.host}/"

  import = var.import_path != null

  # Nodes that reach the host or its files. Setting NODES_EXCLUDE replaces
  # n8n's default list (executeCommand, localFileTrigger), so both are repeated.
  # None of the imported workflows use them (checked 2026-12-10).
  excluded_nodes = [
    "n8n-nodes-base.executeCommand",
    "n8n-nodes-base.localFileTrigger",
    "n8n-nodes-base.readWriteFile",
    "n8n-nodes-base.ssh",
    "n8n-nodes-base.git",
  ]

  # Changes when a secret value changes. Used as the Secret's write-only
  # revision and as a pod template annotation, so a new value rolls the pod
  # (the values reach n8n as environment variables, read only at start-up).
  secret_revision = parseint(substr(sha256(join(":", [var.encryption_key, var.runners_auth_token])), 0, 8), 16)
}

# Restricted: both images run as UID 1000 (node, runner) with no capabilities
# and no privilege escalation, so the strictest Pod Security level fits.
resource "kubernetes_namespace_v1" "n8n" {
  metadata {
    name = var.namespace

    labels = {
      "pod-security.kubernetes.io/enforce" = "restricted"
      "pod-security.kubernetes.io/audit"   = "restricted"
      "pod-security.kubernetes.io/warn"    = "restricted"
    }
  }
}

# ---------------------------------------------------------------------------
# Secrets
# ---------------------------------------------------------------------------

resource "kubernetes_secret_v1" "n8n" {
  metadata {
    name      = "n8n-secrets"
    namespace = kubernetes_namespace_v1.n8n.metadata[0].name
  }

  type = "Opaque"

  data_wo = {
    N8N_ENCRYPTION_KEY     = var.encryption_key
    N8N_RUNNERS_AUTH_TOKEN = var.runners_auth_token
  }

  data_wo_revision = local.secret_revision
}

# ---------------------------------------------------------------------------
# Storage
# ---------------------------------------------------------------------------

# SQLite runs in WAL mode and needs reliable file locking, so it lives on an
# iSCSI block volume, not on NFS. The StorageClass keeps the volume (Retain).
resource "kubernetes_persistent_volume_claim_v1" "data" {
  metadata {
    name      = "n8n-data"
    namespace = kubernetes_namespace_v1.n8n.metadata[0].name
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

# The existing n8n data on TrueNAS (var.import_path), mounted read-only so the
# init container can copy it once. A PV/PVC instead of an inline NFS volume,
# because the restricted Pod Security level does not allow inline NFS.
resource "kubernetes_persistent_volume_v1" "import" {
  count = local.import ? 1 : 0

  metadata {
    name = "n8n-import"
  }

  spec {
    capacity = {
      storage = "1Gi"
    }

    access_modes                     = ["ReadOnlyMany"]
    persistent_volume_reclaim_policy = "Retain"
    storage_class_name               = ""
    mount_options                    = ["nfsvers=4.1"]

    persistent_volume_source {
      nfs {
        server    = var.storage_server_ip
        path      = var.import_path
        read_only = true
      }
    }
  }
}

resource "kubernetes_persistent_volume_claim_v1" "import" {
  count = local.import ? 1 : 0

  metadata {
    name      = "n8n-import"
    namespace = kubernetes_namespace_v1.n8n.metadata[0].name
  }

  spec {
    access_modes       = ["ReadOnlyMany"]
    storage_class_name = ""
    volume_name        = kubernetes_persistent_volume_v1.import[0].metadata[0].name

    resources {
      requests = {
        storage = "1Gi"
      }
    }
  }
}

# ---------------------------------------------------------------------------
# Deployment
# ---------------------------------------------------------------------------

resource "kubernetes_deployment_v1" "n8n" {
  metadata {
    name      = "n8n"
    namespace = kubernetes_namespace_v1.n8n.metadata[0].name
    labels    = local.labels
  }

  spec {
    replicas = 1

    # One SQLite writer on a ReadWriteOnce volume: stop the old pod first.
    strategy {
      type = "Recreate"
    }

    selector {
      match_labels = local.labels
    }

    template {
      metadata {
        labels = local.labels

        annotations = {
          "checksum/secrets" = tostring(local.secret_revision)
        }
      }

      spec {
        automount_service_account_token = false

        # A Service named n8n would inject N8N_PORT=tcp://..., which n8n reads
        # as its own port setting.
        enable_service_links = false

        security_context {
          run_as_non_root        = true
          run_as_user            = 1000
          run_as_group           = 1000
          fs_group               = 1000
          fs_group_change_policy = "OnRootMismatch"

          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        dynamic "affinity" {
          for_each = length(var.avoid_nodes) > 0 ? [1] : []

          content {
            node_affinity {
              required_during_scheduling_ignored_during_execution {
                node_selector_term {
                  match_expressions {
                    key      = "kubernetes.io/hostname"
                    operator = "NotIn"
                    values   = var.avoid_nodes
                  }
                }
              }
            }
          }
        }

        # Copies the existing data folder onto the empty volume on first start.
        # Skips when a database already exists, so later restarts never
        # overwrite it. Fails if the source has no database, instead of letting
        # n8n start empty.
        dynamic "init_container" {
          for_each = local.import ? [1] : []

          content {
            name    = "import-existing-data"
            image   = "n8nio/n8n:${var.n8n_version}"
            command = ["sh", "-c", "if [ -e /home/node/.n8n/database.sqlite ]; then echo 'n8n data present, nothing to import'; elif [ -e /import/database.sqlite ]; then cp -a /import/. /home/node/.n8n/ && echo 'imported existing n8n data'; else echo 'import source has no database.sqlite' >&2; exit 1; fi"]

            security_context {
              allow_privilege_escalation = false
              read_only_root_filesystem  = true
              run_as_non_root            = true

              capabilities {
                drop = ["ALL"]
              }
            }

            volume_mount {
              name       = "data"
              mount_path = "/home/node/.n8n"
            }

            volume_mount {
              name       = "import"
              mount_path = "/import"
              read_only  = true
            }
          }
        }

        container {
          name              = "n8n"
          image             = "n8nio/n8n:${var.n8n_version}"
          image_pull_policy = "IfNotPresent"

          port {
            name           = "http"
            container_port = 5678
            protocol       = "TCP"
          }

          # URLs: the editor and webhook URLs shown in the UI use the tailnet
          # hostname. Minecraft calls webhooks on the ClusterIP Service instead.
          env {
            name  = "N8N_HOST"
            value = local.host
          }

          env {
            name  = "N8N_PROTOCOL"
            value = "https"
          }

          env {
            name  = "N8N_PORT"
            value = "5678"
          }

          env {
            name  = "N8N_EDITOR_BASE_URL"
            value = local.url
          }

          # WEBHOOK_URL is a deprecated alias of N8N_WEBHOOK_URL since 2.35.
          env {
            name  = "N8N_WEBHOOK_URL"
            value = local.url
          }

          # One proxy in front: the Tailscale ingress proxy pod.
          env {
            name  = "N8N_PROXY_HOPS"
            value = "1"
          }

          env {
            name  = "N8N_SECURE_COOKIE"
            value = "true"
          }

          # Hardening
          env {
            name  = "N8N_BLOCK_ENV_ACCESS_IN_NODE"
            value = "true"
          }

          env {
            name  = "N8N_ENFORCE_SETTINGS_FILE_PERMISSIONS"
            value = "true"
          }

          env {
            name  = "NODES_EXCLUDE"
            value = jsonencode(local.excluded_nodes)
          }

          # Telemetry and calls home
          env {
            name  = "N8N_DIAGNOSTICS_ENABLED"
            value = "false"
          }

          env {
            name  = "N8N_VERSION_NOTIFICATIONS_ENABLED"
            value = "false"
          }

          env {
            name  = "N8N_PERSONALIZATION_ENABLED"
            value = "false"
          }

          # Task runners: external mode with the sidecar below, over localhost.
          env {
            name  = "N8N_RUNNERS_MODE"
            value = "external"
          }

          env {
            name  = "N8N_RUNNERS_BROKER_LISTEN_ADDRESS"
            value = "127.0.0.1"
          }

          env {
            name  = "N8N_NATIVE_PYTHON_RUNNER"
            value = "true"
          }

          env {
            name  = "GENERIC_TIMEZONE"
            value = var.timezone
          }

          env {
            name  = "TZ"
            value = var.timezone
          }

          env {
            name = "N8N_ENCRYPTION_KEY"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.n8n.metadata[0].name
                key  = "N8N_ENCRYPTION_KEY"
              }
            }
          }

          env {
            name = "N8N_RUNNERS_AUTH_TOKEN"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.n8n.metadata[0].name
                key  = "N8N_RUNNERS_AUTH_TOKEN"
              }
            }
          }

          # Measured on 2.50.9 with an empty database: about 400Mi idle and a
          # peak of 880Mi while the startup assets are built.
          resources {
            requests = {
              cpu    = "100m"
              memory = "512Mi"
            }

            limits = {
              memory = "1536Mi"
            }
          }

          # Database migrations run before the HTTP server answers. Allow up to
          # 10 minutes after an upgrade before liveness checks start.
          startup_probe {
            http_get {
              path = "/healthz/readiness"
              port = 5678
            }

            period_seconds    = 10
            timeout_seconds   = 5
            failure_threshold = 60
          }

          # /healthz/readiness answers 200 only when the database is connected
          # and migrated; /healthz only says the process answers.
          readiness_probe {
            http_get {
              path = "/healthz/readiness"
              port = 5678
            }

            period_seconds  = 10
            timeout_seconds = 5
          }

          liveness_probe {
            http_get {
              path = "/healthz"
              port = 5678
            }

            period_seconds    = 20
            timeout_seconds   = 5
            failure_threshold = 5
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            run_as_non_root            = true

            capabilities {
              drop = ["ALL"]
            }
          }

          volume_mount {
            name       = "data"
            mount_path = "/home/node/.n8n"
          }

          # n8n writes its compiled editor assets here at startup.
          volume_mount {
            name       = "cache"
            mount_path = "/home/node/.cache"
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }
        }

        # Runs Code node JavaScript and Python in separate processes, so a
        # sandbox escape lands in this container, not in n8n with its
        # credentials and database.
        container {
          name              = "task-runners"
          image             = "n8nio/runners:${var.n8n_version}"
          image_pull_policy = "IfNotPresent"

          env {
            name  = "N8N_RUNNERS_TASK_BROKER_URI"
            value = "http://127.0.0.1:5679"
          }

          env {
            name = "N8N_RUNNERS_AUTH_TOKEN"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.n8n.metadata[0].name
                key  = "N8N_RUNNERS_AUTH_TOKEN"
              }
            }
          }

          env {
            name  = "TZ"
            value = var.timezone
          }

          # The launcher idles at a few MiB; each Code node task starts a
          # runner process.
          resources {
            requests = {
              cpu    = "50m"
              memory = "64Mi"
            }

            limits = {
              memory = "512Mi"
            }
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            run_as_non_root            = true

            capabilities {
              drop = ["ALL"]
            }
          }

          volume_mount {
            name       = "runner-tmp"
            mount_path = "/tmp"
          }

          volume_mount {
            name       = "runner-config"
            mount_path = "/etc/n8n-task-runners.json"
            sub_path   = "n8n-task-runners.json"
            read_only  = true
          }
        }

        volume {
          name = "runner-config"

          config_map {
            name = kubernetes_config_map_v1.runner_config.metadata[0].name
          }
        }

        volume {
          name = "data"

          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.data.metadata[0].name
          }
        }

        dynamic "volume" {
          for_each = local.import ? [1] : []

          content {
            name = "import"

            persistent_volume_claim {
              claim_name = kubernetes_persistent_volume_claim_v1.import[0].metadata[0].name
              read_only  = true
            }
          }
        }

        volume {
          name = "cache"

          empty_dir {}
        }

        volume {
          name = "tmp"

          empty_dir {}
        }

        volume {
          name = "runner-tmp"

          empty_dir {}
        }
      }
    }
  }

  depends_on = [
    kubernetes_secret_v1.n8n
  ]

  # `kubectl rollout restart` sets this annotation. Ignoring it means a
  # manual restart causes no drift and no second restart on the next apply.
  lifecycle {
    ignore_changes = [
      spec[0].template[0].metadata[0].annotations["kubectl.kubernetes.io/restartedAt"],
    ]
  }
}

# ---------------------------------------------------------------------------
# Service and Tailscale-only HTTPS ingress
# ---------------------------------------------------------------------------

# ClusterIP only. The Tailscale proxy and the Minecraft namespace reach n8n
# through it; network-policies.tf decides who may connect.
resource "kubernetes_service_v1" "n8n" {
  metadata {
    name      = "n8n"
    namespace = kubernetes_namespace_v1.n8n.metadata[0].name
    labels    = local.labels
  }

  spec {
    type     = "ClusterIP"
    selector = local.labels

    port {
      name        = "http"
      port        = 5678
      target_port = "http"
      protocol    = "TCP"
    }
  }
}

resource "kubernetes_ingress_v1" "n8n" {
  metadata {
    name      = "n8n"
    namespace = kubernetes_namespace_v1.n8n.metadata[0].name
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
              name = kubernetes_service_v1.n8n.metadata[0].name

              port {
                number = 5678
              }
            }
          }
        }
      }
    }
  }
}

# The runner image's own launcher config, with one change: Code nodes may also
# use the "net" module, for Minecraft RCON. The launcher ignores this setting
# as a container environment variable. The network policy still decides where
# connections can go: only RCON in the cluster and HTTPS on the internet.
# Copied from n8nio/runners:3.5.6; compare it after every n8n upgrade.
locals {
  runner_config = {
    "task-runners" = [
      {
        "runner-type" = "javascript"
        "workdir"     = "/home/runner"
        "command"     = "/usr/local/bin/node"
        "args" = [
          "--disallow-code-generation-from-strings",
          "--disable-proto=delete",
          "--no-experimental-webstorage",
          "/opt/runners/task-runner-javascript/dist/start.js",
        ]
        "health-check-server-port" = "5681"
        "allowed-env" = [
          "PATH",
          "GENERIC_TIMEZONE",
          "NODE_OPTIONS",
          "NODE_PATH",
          "N8N_RUNNERS_AUTO_SHUTDOWN_TIMEOUT",
          "N8N_RUNNERS_GRACEFUL_SHUTDOWN_TIMEOUT",
          "N8N_RUNNERS_SHUTDOWN_FORCE_KILL_MARGIN",
          "N8N_RUNNERS_TASK_TIMEOUT",
          "N8N_RUNNERS_MAX_CONCURRENCY",
          "N8N_SENTRY_DSN",
          "N8N_VERSION",
          "ENVIRONMENT",
          "DEPLOYMENT_NAME",
          "HOME",
        ]
        "env-overrides" = {
          "NODE_FUNCTION_ALLOW_BUILTIN"          = "crypto,net"
          "NODE_FUNCTION_ALLOW_EXTERNAL"         = "moment"
          "N8N_RUNNERS_HEALTH_CHECK_SERVER_HOST" = "0.0.0.0"
        }
      },
      {
        "runner-type" = "python"
        "workdir"     = "/home/runner"
        "command"     = "/opt/runners/task-runner-python/.venv/bin/python"
        "args" = [
          "-I",
          "-B",
          "-X",
          "disable_remote_debug",
          "-m",
          "src.main",
        ]
        "health-check-server-port" = "5682"
        "allowed-env" = [
          "PATH",
          "N8N_RUNNERS_LAUNCHER_LOG_LEVEL",
          "N8N_RUNNERS_AUTO_SHUTDOWN_TIMEOUT",
          "N8N_RUNNERS_GRACEFUL_SHUTDOWN_TIMEOUT",
          "N8N_RUNNERS_TASK_TIMEOUT",
          "N8N_RUNNERS_MAX_CONCURRENCY",
          "N8N_SENTRY_DSN",
          "N8N_VERSION",
          "ENVIRONMENT",
          "DEPLOYMENT_NAME",
        ]
        "env-overrides" = {
          "N8N_RUNNERS_STDLIB_ALLOW"   = ""
          "N8N_RUNNERS_EXTERNAL_ALLOW" = ""
        }
      },
    ]
  }
}

resource "kubernetes_config_map_v1" "runner_config" {
  metadata {
    name      = "n8n-task-runners"
    namespace = kubernetes_namespace_v1.n8n.metadata[0].name
  }

  data = {
    "n8n-task-runners.json" = jsonencode(local.runner_config)
  }
}

