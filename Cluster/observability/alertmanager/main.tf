locals {
  # The email receiver and the dead man's switch only exist when their
  # settings are set (in secrets.auto.tfvars).
  email_enabled = (
    var.alert_email_to != null &&
    var.alert_email_from != null &&
    var.smtp_password != null
  )
  healthchecks_enabled = var.healthchecks_ping_url != null

  alertmanager_config = yamlencode({
    route = {
      receiver        = "ntfy"
      group_by        = ["alertname", "namespace"]
      group_wait      = "30s"
      group_interval  = "5m"
      repeat_interval = "12h"

      routes = concat(
        [
          # Watchdog always fires. Send it every minute to the dead man's
          # switch, which notifies when it stops arriving. It never goes to
          # ntfy or email.
          {
            receiver        = local.healthchecks_enabled ? "healthchecks" : "null"
            matchers        = ["alertname =\"Watchdog\""]
            group_wait      = "0s"
            group_interval  = "1m"
            repeat_interval = "1m"
          },
        ],
        local.email_enabled ? [
          # Critical alerts also go by email, which does not depend on our
          # own ingress (ntfy on the phone does). continue = true sends them
          # on to the routes below, which end in a catch-all ntfy route
          # (once a route has matched, the default receiver is not used).
          {
            receiver = "email"
            matchers = ["severity =\"critical\""]
            continue = true
          },
        ] : [],
        [
          {
            receiver = "ntfy"
            matchers = [
              "alertname =\"KubernetesContainerRestartingFrequently\""
            ]
            group_by = ["alertname", "namespace", "pod"]
          },
          # Everything else, including critical alerts after the email route.
          {
            receiver = "ntfy"
          },
        ]
      )
    }

    # One cause, one alert: when every site answers 403, don't also send
    # SiteDown for each of them.
    inhibit_rules = [
      {
        source_matchers = ["alertname =\"AllSitesForbidden\""]
        target_matchers = ["alertname =\"SiteDown\""]
      }
    ]

    receivers = concat([
      # Drops what it receives (Watchdog when no dead man's switch is set).
      {
        name = "null"
      },
      {
        name = "ntfy"

        webhook_configs = [
          {
            url           = var.ntfy_url
            send_resolved = true

            http_config = {
              authorization = {
                type        = "Bearer"
                credentials = var.ntfy_alertmanager_token
              }
            }
          }
        ]
      }
      ], local.email_enabled ? [
      # Email through an outside SMTP server (default Gmail), so critical
      # alerts arrive even when our own ingress, and so ntfy on the phone,
      # is down.
      {
        name = "email"

        email_configs = [
          {
            to            = var.alert_email_to
            from          = var.alert_email_from
            smarthost     = var.smtp_smarthost
            auth_username = var.alert_email_from
            auth_password = var.smtp_password
            require_tls   = true
            send_resolved = true
          }
        ]
      }
      ] : [], local.healthchecks_enabled ? [
      # Dead man's switch: healthchecks.io notifies when Watchdog stops.
      {
        name = "healthchecks"

        webhook_configs = [
          {
            url           = var.healthchecks_ping_url
            send_resolved = false
          }
        ]
      }
    ] : [])
  })
}

locals {
  # The image runs as nobody. fsGroup lets that user write to the iSCSI
  # volume; the rest matches the restricted Pod Security level.
  security_context = {
    runAsNonRoot        = true
    runAsUser           = 65534
    runAsGroup          = 65534
    fsGroup             = 65534
    fsGroupChangePolicy = "OnRootMismatch"
    seccompProfile = {
      type = "RuntimeDefault"
    }
  }
}

resource "kubernetes_secret_v1" "alertmanager_config" {
  metadata {
    name      = "alertmanager-main"
    namespace = var.namespace

    labels = {
      "app.kubernetes.io/name" = "alertmanager"
    }
  }

  type = "Opaque"

  data_wo = {
    "alertmanager.yaml" = local.alertmanager_config
  }

  # Update the write-only Secret whenever the configuration changes.
  data_wo_revision = parseint(
    substr(sha256(local.alertmanager_config), 0, 8),
    16
  )
}

resource "helm_release" "alertmanager" {
  name      = "alertmanager"
  chart     = "${path.module}/config-chart"
  namespace = var.namespace

  create_namespace = false

  wait    = true
  atomic  = true
  timeout = 600

  values = [
    yamlencode({
      alertmanager = {
        name         = "main"
        replicas     = var.replicas
        retention    = var.retention
        configSecret = kubernetes_secret_v1.alertmanager_config.metadata[0].name

        securityContext = local.security_context

        storage = {
          storageClassName = var.storage_class_name
          size             = var.storage_size
        }

        resources = {
          requests = {
            cpu    = "50m"
            memory = "128Mi"
          }

          limits = {
            memory = "256Mi"
          }
        }
      }
    })
  ]

  depends_on = [
    kubernetes_secret_v1.alertmanager_config
  ]
}

resource "kubernetes_service_v1" "alertmanager" {
  metadata {
    name      = "alertmanager-main"
    namespace = var.namespace
  }

  spec {
    type = "ClusterIP"

    selector = {
      alertmanager = "main"
    }

    port {
      name        = "web"
      port        = 9093
      target_port = "web"
      protocol    = "TCP"
    }
  }

  depends_on = [
    helm_release.alertmanager
  ]
}