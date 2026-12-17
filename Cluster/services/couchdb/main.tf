# CouchDB, the sync server for Obsidian's Self-hosted LiveSync plugin.
#
# Reachable only on the tailnet (Tailscale ingress with HTTPS, like n8n),
# because Obsidian on iOS and Android only syncs over HTTPS with a valid
# certificate. There is no Traefik route and no public DNS name. Fauxton, the
# admin UI at /_utils, is served on the same port and is just as tailnet-only.
#
# Single node. The image starts Erlang without -name (nonode@nohost), so no
# Erlang distribution runs: nothing listens on 4369 (epmd) or 9100, and the
# Service only exposes 5984. Checked on 3.5.3 on 2026-12-11.
#
# Obsidian logs in as a separate non-admin user that is a member of one
# database only. The couchdb-init Job creates the database and the user and
# sets the database's _security document; it is safe to run again.

locals {
  labels = {
    "app.kubernetes.io/name" = "couchdb"
  }

  init_labels = {
    "app.kubernetes.io/name" = "couchdb-init"
  }

  host = "${var.tailscale_hostname}.${var.tailnet_domain}"
  url  = "https://${local.host}"

  service_url = "http://couchdb.${var.namespace}.svc.cluster.local:5984"

  # The server UUID is written to local.d/docker.ini when it is missing. That
  # directory is an emptyDir, so a fixed value keeps the UUID stable across
  # restarts.
  server_uuid = md5("couchdb/${var.namespace}")

  # The settings Self-hosted LiveSync applies (utils/couchdb/provision.ts in
  # vrtmrz/obsidian-livesync, checked 2026-12-11), as an ini file instead of
  # API calls. single_node and [cluster] n replace the plugin's
  # _cluster_setup enable_single_node call. require_valid_user_except_for_up
  # lets the kubelet probe /_up without credentials; everything else needs a
  # login. The CORS headers and methods are the plugin's documented reverse
  # proxy values.
  livesync_ini = join("\n", [
    "[couchdb]",
    "single_node = true",
    "max_document_size = 50000000",
    "uuid = ${local.server_uuid}",
    "",
    "[cluster]",
    "n = 1",
    "",
    "[chttpd]",
    "require_valid_user = true",
    "require_valid_user_except_for_up = true",
    "max_http_request_size = 4294967296",
    "enable_cors = true",
    "",
    "[chttpd_auth]",
    "require_valid_user = true",
    "",
    "[httpd]",
    "WWW-Authenticate = Basic realm=\"couchdb\"",
    "enable_cors = true",
    "",
    "[cors]",
    "origins = ${join(",", var.cors_origins)}",
    "credentials = true",
    "headers = accept, authorization, content-type, origin, referer",
    "methods = GET, PUT, POST, HEAD, DELETE",
    "max_age = 3600",
    "",
  ])

  # Creates the database, creates the sync user or resets its password when
  # it no longer matches, and makes the user the only member of the database.
  # Credentials go to curl through config files in a memory-backed /tmp, never
  # on the command line.
  init_script = join(" ", [
    "set -eu; umask 077; U=\"$COUCHDB_URL\";",
    "until curl -sf \"$U/_up\" >/dev/null; do echo 'waiting for CouchDB'; sleep 2; done;",
    "printf 'user = \"%s:%s\"\\n' \"$COUCHDB_USER\" \"$COUCHDB_PASSWORD\" > /tmp/admin.cfg;",
    "printf 'user = \"%s:%s\"\\n' \"$SYNC_USER\" \"$SYNC_PASSWORD\" > /tmp/sync.cfg;",
    "code=$(curl -sS -K /tmp/admin.cfg -o /tmp/out -w '%%{http_code}' -X PUT \"$U/$SYNC_DATABASE\");",
    "case \"$code\" in 201|202) echo \"created database $SYNC_DATABASE\";; 412) echo \"database $SYNC_DATABASE exists\";; *) echo \"create database failed: $code\" >&2; cat /tmp/out >&2; exit 1;; esac;",
    "code=$(curl -sS -K /tmp/sync.cfg -o /dev/null -w '%%{http_code}' \"$U/_session\");",
    "if [ \"$code\" = 200 ]; then echo \"user $SYNC_USER exists with the current password\"; else",
    "code=$(curl -sS -K /tmp/admin.cfg -o /tmp/out -w '%%{http_code}' \"$U/_users/org.couchdb.user:$SYNC_USER\");",
    "revfield=''; if [ \"$code\" = 200 ]; then revfield=$(sed -n 's/.*\"_rev\":\"\\([^\"]*\\)\".*/\"_rev\":\"\\1\",/p' /tmp/out); fi;",
    "printf '{\"_id\":\"org.couchdb.user:%s\",%s\"name\":\"%s\",\"type\":\"user\",\"roles\":[],\"password\":\"%s\"}' \"$SYNC_USER\" \"$revfield\" \"$SYNC_USER\" \"$SYNC_PASSWORD\" > /tmp/user.json;",
    "code=$(curl -sS -K /tmp/admin.cfg -o /tmp/out -w '%%{http_code}' -X PUT -H 'Content-Type: application/json' --data-binary @/tmp/user.json \"$U/_users/org.couchdb.user:$SYNC_USER\"); rm -f /tmp/user.json;",
    "case \"$code\" in 201|202) echo \"user $SYNC_USER created or password updated\";; *) echo \"user update failed: $code\" >&2; cat /tmp/out >&2; exit 1;; esac; fi;",
    "printf '{\"admins\":{\"names\":[],\"roles\":[\"_admin\"]},\"members\":{\"names\":[\"%s\"],\"roles\":[]}}' \"$SYNC_USER\" > /tmp/security.json;",
    "code=$(curl -sS -K /tmp/admin.cfg -o /tmp/out -w '%%{http_code}' -X PUT -H 'Content-Type: application/json' --data-binary @/tmp/security.json \"$U/$SYNC_DATABASE/_security\");",
    "case \"$code\" in 200) echo \"only $SYNC_USER and server admins can use $SYNC_DATABASE\";; *) echo \"security update failed: $code\" >&2; cat /tmp/out >&2; exit 1;; esac;",
    "rm -f /tmp/admin.cfg /tmp/sync.cfg /tmp/out",
  ])

  secret_revision = parseint(substr(sha256(join(":", [var.admin_username, var.admin_password, var.couchdb_secret, var.sync_username, var.sync_password])), 0, 8), 16)

  # The couchdb user and group in the official image.
  uid = 5984
}

# Restricted: the image runs as the couchdb user (UID 5984) with no
# capabilities, no privilege escalation and a read-only root filesystem.
resource "kubernetes_namespace_v1" "couchdb" {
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
# Secrets and configuration
# ---------------------------------------------------------------------------

resource "kubernetes_secret_v1" "couchdb" {
  metadata {
    name      = "couchdb-secrets"
    namespace = kubernetes_namespace_v1.couchdb.metadata[0].name
  }

  type = "Opaque"

  data_wo = {
    COUCHDB_USER     = var.admin_username
    COUCHDB_PASSWORD = var.admin_password
    COUCHDB_SECRET   = var.couchdb_secret
    SYNC_USER        = var.sync_username
    SYNC_PASSWORD    = var.sync_password
  }

  data_wo_revision = local.secret_revision
}

resource "kubernetes_config_map_v1" "livesync" {
  metadata {
    name      = "couchdb-livesync"
    namespace = kubernetes_namespace_v1.couchdb.metadata[0].name
  }

  data = {
    "10-livesync.ini" = local.livesync_ini
  }
}

# ---------------------------------------------------------------------------
# Storage
# ---------------------------------------------------------------------------

# CouchDB needs a local filesystem with working fsync, so the data lives on
# an iSCSI block volume, not on NFS. The StorageClass keeps the volume
# (Retain).
resource "kubernetes_persistent_volume_claim_v1" "data" {
  metadata {
    name      = "couchdb-data"
    namespace = kubernetes_namespace_v1.couchdb.metadata[0].name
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

# ---------------------------------------------------------------------------
# Deployment
# ---------------------------------------------------------------------------

resource "kubernetes_deployment_v1" "couchdb" {
  metadata {
    name      = "couchdb"
    namespace = kubernetes_namespace_v1.couchdb.metadata[0].name
    labels    = local.labels
  }

  spec {
    replicas = 1

    # One writer on a ReadWriteOnce volume: stop the old pod first.
    strategy {
      type = "Recreate"
    }

    selector {
      match_labels = local.labels
    }

    template {
      metadata {
        labels = local.labels

        # The ini file is mounted with subPath and the credentials come from
        # environment variables, so neither reaches a running pod. A change
        # to either rolls the pod.
        annotations = {
          "checksum/config"  = sha256(local.livesync_ini)
          "checksum/secrets" = tostring(local.secret_revision)
        }
      }

      spec {
        automount_service_account_token = false
        enable_service_links            = false

        security_context {
          run_as_non_root        = true
          run_as_user            = local.uid
          run_as_group           = local.uid
          fs_group               = local.uid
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

        container {
          name              = "couchdb"
          image             = "couchdb:${var.couchdb_version}"
          image_pull_policy = "IfNotPresent"

          port {
            name           = "http"
            container_port = 5984
            protocol       = "TCP"
          }

          # The entrypoint appends the admin (hashed by CouchDB at startup) and
          # the cookie secret to local.d/docker.ini when they are missing.
          # COUCHDB_ERLANG_COOKIE and NODENAME are not set: there is no
          # distribution to protect, and both would write to the read-only
          # root filesystem.
          env {
            name = "COUCHDB_USER"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.couchdb.metadata[0].name
                key  = "COUCHDB_USER"
              }
            }
          }

          env {
            name = "COUCHDB_PASSWORD"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.couchdb.metadata[0].name
                key  = "COUCHDB_PASSWORD"
              }
            }
          }

          env {
            name = "COUCHDB_SECRET"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.couchdb.metadata[0].name
                key  = "COUCHDB_SECRET"
              }
            }
          }

          # The CouchDB docs give no sizing. Measured on 3.5.3 with an empty
          # database: about 105Mi idle.
          resources {
            requests = {
              cpu    = "50m"
              memory = "256Mi"
            }

            limits = {
              memory = "1Gi"
            }
          }

          # /_up answers 200 without credentials once CouchDB serves requests
          # (require_valid_user_except_for_up).
          startup_probe {
            http_get {
              path = "/_up"
              port = 5984
            }

            period_seconds    = 5
            timeout_seconds   = 5
            failure_threshold = 60
          }

          readiness_probe {
            http_get {
              path = "/_up"
              port = 5984
            }

            period_seconds  = 10
            timeout_seconds = 5
          }

          liveness_probe {
            http_get {
              path = "/_up"
              port = 5984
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
            mount_path = "/opt/couchdb/data"
          }

          # Writable: the entrypoint creates docker.ini here, and CouchDB
          # writes runtime config changes to it (the last file in the chain).
          # Memory-backed, so the admin entry never lands on the node's disk
          # and Fauxton config edits are dropped on restart; Terraform stays
          # the source of truth.
          volume_mount {
            name       = "local-d"
            mount_path = "/opt/couchdb/etc/local.d"
          }

          # Read-only, inside the writable directory above. It sorts before
          # docker.ini, so CouchDB never tries to write to it.
          volume_mount {
            name       = "livesync-config"
            mount_path = "/opt/couchdb/etc/local.d/10-livesync.ini"
            sub_path   = "10-livesync.ini"
            read_only  = true
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }
        }

        volume {
          name = "data"

          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.data.metadata[0].name
          }
        }

        volume {
          name = "local-d"

          empty_dir {
            medium     = "Memory"
            size_limit = "1Mi"
          }
        }

        volume {
          name = "livesync-config"

          config_map {
            name = kubernetes_config_map_v1.livesync.metadata[0].name
          }
        }

        volume {
          name = "tmp"

          empty_dir {
            size_limit = "64Mi"
          }
        }
      }
    }
  }

  depends_on = [
    kubernetes_secret_v1.couchdb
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

# ClusterIP, port 5984 only. The Erlang distribution ports are never exposed
# (and nothing listens on them).
resource "kubernetes_service_v1" "couchdb" {
  metadata {
    name      = "couchdb"
    namespace = kubernetes_namespace_v1.couchdb.metadata[0].name
    labels    = local.labels
  }

  spec {
    type     = "ClusterIP"
    selector = local.labels

    port {
      name        = "http"
      port        = 5984
      target_port = "http"
      protocol    = "TCP"
    }
  }
}

resource "kubernetes_ingress_v1" "couchdb" {
  metadata {
    name      = "couchdb"
    namespace = kubernetes_namespace_v1.couchdb.metadata[0].name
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
              name = kubernetes_service_v1.couchdb.metadata[0].name

              port {
                number = 5984
              }
            }
          }
        }
      }
    }
  }
}

# ---------------------------------------------------------------------------
# Database, sync user and _security (runs after CouchDB is ready)
# ---------------------------------------------------------------------------

# Replaced, and so run again, whenever the database name or a credential
# changes (the annotations change the pod template). Uses the CouchDB image
# because it already contains curl.
resource "kubernetes_job_v1" "init" {
  metadata {
    name      = "couchdb-init"
    namespace = kubernetes_namespace_v1.couchdb.metadata[0].name
    labels    = local.init_labels
  }

  spec {
    backoff_limit           = 3
    active_deadline_seconds = 300

    template {
      metadata {
        labels = local.init_labels

        annotations = {
          "checksum/secrets" = tostring(local.secret_revision)
          "checksum/script"  = sha256(local.init_script)
        }
      }

      spec {
        restart_policy                  = "Never"
        automount_service_account_token = false
        enable_service_links            = false

        security_context {
          run_as_non_root = true
          run_as_user     = local.uid
          run_as_group    = local.uid

          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name              = "init"
          image             = "couchdb:${var.couchdb_version}"
          image_pull_policy = "IfNotPresent"
          command           = ["sh", "-c", local.init_script]

          env {
            name  = "COUCHDB_URL"
            value = local.service_url
          }

          env {
            name  = "SYNC_DATABASE"
            value = var.database
          }

          env {
            name = "COUCHDB_USER"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.couchdb.metadata[0].name
                key  = "COUCHDB_USER"
              }
            }
          }

          env {
            name = "COUCHDB_PASSWORD"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.couchdb.metadata[0].name
                key  = "COUCHDB_PASSWORD"
              }
            }
          }

          env {
            name = "SYNC_USER"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.couchdb.metadata[0].name
                key  = "SYNC_USER"
              }
            }
          }

          env {
            name = "SYNC_PASSWORD"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.couchdb.metadata[0].name
                key  = "SYNC_PASSWORD"
              }
            }
          }

          resources {
            requests = {
              cpu    = "10m"
              memory = "16Mi"
            }

            limits = {
              memory = "64Mi"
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
            name       = "tmp"
            mount_path = "/tmp"
          }
        }

        volume {
          name = "tmp"

          empty_dir {
            medium     = "Memory"
            size_limit = "1Mi"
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
      }
    }
  }

  wait_for_completion = true

  timeouts {
    create = "6m"
    update = "6m"
  }

  depends_on = [
    kubernetes_deployment_v1.couchdb,
    kubernetes_service_v1.couchdb
  ]
}
