# Keeps the iSCSI replacement timeout (recovery_tmo) at 600 s instead of the
# default 120 s, so a TrueNAS reboot makes I/O wait instead of ext4 going
# read-only. The CSI driver cannot set it, and Talos 1.13 cannot provide an
# iscsid.conf on the host. See "iSCSI timeout" in docs/storage.md.
#
# The kernel keeps a value written here when a session reconnects, but every
# new session (a volume mounted again) starts at 120 s, hence the loop.

locals {
  iscsi_timeout_labels = {
    "app.kubernetes.io/name" = "iscsi-timeout"
  }

  iscsi_timeout_script = <<-EOT
    trap 'exit 0' TERM INT
    echo "keeping recovery_tmo at $TIMEOUT_SECONDS s"

    while :; do
      for file in /host-platform/host*/session*/iscsi_session/session*/recovery_tmo; do
        # No session on this node: the pattern stays unexpanded.
        [ -e "$file" ] || continue

        old=$(cat "$file" 2>/dev/null)
        [ "$old" = "$TIMEOUT_SECONDS" ] && continue

        dir=$(dirname "$file")
        target=$(cat "$dir/targetname" 2>/dev/null)

        # The kernel refuses the write while the session is down; the next
        # round tries again.
        echo "$TIMEOUT_SECONDS" 2>/dev/null > "$file"
        new=$(cat "$file" 2>/dev/null)

        if [ "$new" = "$TIMEOUT_SECONDS" ]; then
          echo "$(basename "$dir") $old -> $new s ($target)"
        else
          echo "$(basename "$dir") FAILED, still $new s ($target)"
        fi
      done

      sleep "$INTERVAL_SECONDS" &
      wait $!
    done
  EOT
}

# The pods need no network at all.
resource "kubernetes_network_policy_v1" "iscsi_timeout" {
  metadata {
    name      = "iscsi-timeout-deny-all"
    namespace = kubernetes_namespace_v1.truenas_csi.metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = local.iscsi_timeout_labels
    }

    policy_types = ["Ingress", "Egress"]
  }
}

resource "kubernetes_daemon_set_v1" "iscsi_timeout" {
  metadata {
    name      = "iscsi-timeout"
    namespace = kubernetes_namespace_v1.truenas_csi.metadata[0].name
    labels    = local.iscsi_timeout_labels
  }

  spec {
    selector {
      match_labels = local.iscsi_timeout_labels
    }

    template {
      metadata {
        labels = local.iscsi_timeout_labels
      }

      spec {
        automount_service_account_token  = false
        enable_service_links             = false
        termination_grace_period_seconds = 5

        # Like the CSI node pods: keep it when the node runs out of memory.
        priority_class_name = "system-node-critical"

        # Every worker, also future ones.
        affinity {
          node_affinity {
            required_during_scheduling_ignored_during_execution {
              node_selector_term {
                match_expressions {
                  key      = "node-role.kubernetes.io/control-plane"
                  operator = "DoesNotExist"
                }
              }
            }
          }
        }

        # Root, because only root may write recovery_tmo. Not privileged and
        # without capabilities.
        security_context {
          run_as_user  = 0
          run_as_group = 0

          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name    = "iscsi-timeout"
          image   = "docker.io/library/busybox:1.38.0-musl@sha256:d08c8fa1bd2ff48a2e28bab531d5076edf66eed42730a526557206210ebe529c"
          command = ["sh", "-c", local.iscsi_timeout_script]

          env {
            name  = "TIMEOUT_SECONDS"
            value = "600"
          }

          env {
            name  = "INTERVAL_SECONDS"
            value = "15"
          }

          resources {
            requests = {
              cpu    = "5m"
              memory = "8Mi"
            }

            limits = {
              cpu    = "50m"
              memory = "16Mi"
            }
          }

          security_context {
            privileged                 = false
            allow_privilege_escalation = false
            read_only_root_filesystem  = true

            capabilities {
              drop = ["ALL"]
            }
          }

          volume_mount {
            name       = "platform-devices"
            mount_path = "/host-platform"
          }
        }

        # The iSCSI sessions are below this directory. Nothing else from the
        # host is mounted.
        volume {
          name = "platform-devices"

          host_path {
            path = "/sys/devices/platform"
            type = "Directory"
          }
        }
      }
    }
  }

  depends_on = [
    kubernetes_network_policy_v1.iscsi_timeout
  ]
}
