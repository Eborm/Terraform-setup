# Cluster-wide network policies.
#
# Strategy:
#
#   Application namespaces
#     Default deny via the app-network-policy module, then only the flows each
#     app needs. Immich keeps its policies in services/immich/network-policies.tf
#     because they belong to that module.
#
#   Shared platform namespaces (monitoring, crowdsec)
#     Targeted ingress policies that protect the data stores and APIs.
#     Egress stays open: these components talk to the Kubernetes API, to each
#     other and to the internet in ways that change between chart versions.
#
#   Not covered on purpose
#     kube-system, traefik, cert-manager, metallb-system, truenas-csi,
#     tailscale, node-exporter, kube-state-metrics. These are system
#     components with host networking, API webhooks or cluster-wide scraping.
#     A wrong policy there can take the whole cluster or all ingress down.
#
# Ports below are container ports (what the pod listens on), not Service ports.

# ---------------------------------------------------------------------------
# Application namespaces
# ---------------------------------------------------------------------------

module "netpol_navidrome" {
  source    = "./security/app-network-policy"
  namespace = "navidrome"

  ingress = [
    {
      name       = "navidrome-from-traefik"
      port       = 4533
      pod_labels = { "app.kubernetes.io/name" = "navidrome" }
    },
  ]

  # Artist images and metadata (Last.fm, Spotify, Deezer) over HTTPS.
  internet_egress = [
    {
      name       = "navidrome"
      pod_labels = { "app.kubernetes.io/name" = "navidrome" }
    },
  ]

  allow_same_namespace_egress = false

  depends_on = [module.navidrome]
}

module "netpol_downtify" {
  source    = "./security/app-network-policy"
  namespace = "downtify"

  ingress = [
    {
      name       = "downtify-from-traefik"
      port       = 8000
      pod_labels = { app = "downtify" }
    },
  ]

  # Spotify metadata and audio downloads need the public internet.
  internet_egress = [
    {
      name       = "downtify"
      pod_labels = { app = "downtify" }
      ports      = [80, 443]
    },
  ]

  allow_same_namespace_egress = false

  depends_on = [module.downtify]
}

module "netpol_ntfy" {
  source    = "./security/app-network-policy"
  namespace = "ntfy"

  ingress = [
    {
      name       = "ntfy-from-traefik"
      port       = 8080
      pod_labels = { "app.kubernetes.io/name" = "ntfy" }
    },
    {
      # Alertmanager posts to the in-cluster Service so alerts arrive when Traefik, Cloudflare or DNS are down.
      name            = "ntfy-from-alertmanager"
      port            = 8080
      pod_labels      = { "app.kubernetes.io/name" = "ntfy" }
      from_namespace  = "monitoring"
      from_pod_labels = { "alertmanager" = "main" }
    },
  ]

  # No internet egress: no upstream server, SMTP or web push is configured.

  allow_same_namespace_egress = false

  depends_on = [module.ntfy]
}

module "netpol_infisical" {
  source    = "./security/app-network-policy"
  namespace = "infisical"

  ingress = [
    {
      # The Tailscale operator's proxy pods (in the tailscale namespace)
      # forward tailnet traffic to the Infisical Service. Only the Infisical
      # pods listen on 8080, so no pod selector is needed.
      name           = "infisical-from-tailscale"
      port           = 8080
      from_namespace = "tailscale"
    },
  ]

  # Infisical -> PostgreSQL and Redis stays inside the namespace. Those two
  # already have ingress policies in services/infisical/main.tf.
  allow_same_namespace_egress = true

  # 443: outbound HTTPS. 587: SMTP to smtp.gmail.com for password-reset emails.
  internet_egress = [
    {
      name  = "infisical"
      ports = [443, 587]
    },
  ]

  depends_on = [module.infisical]
}

# The namespace comes from the n8n module output, so these policies depend
# only on the namespace and not on the Deployment.
module "netpol_n8n" {
  source    = "./security/app-network-policy"
  namespace = module.n8n.namespace

  ingress = [
    {
      # The Tailscale operator's proxy pods forward tailnet traffic to the
      # n8n Service, like Infisical. Only n8n listens on 5678.
      name           = "n8n-from-tailscale"
      port           = 5678
      pod_labels     = { "app.kubernetes.io/name" = "n8n" }
      from_namespace = "tailscale"
    },
    {
      # The Minecraft server calls n8n webhooks on the ClusterIP Service.
      name           = "n8n-from-minecraft"
      port           = 5678
      pod_labels     = { "app.kubernetes.io/name" = "n8n" }
      from_namespace = var.minecraft_namespace
    },
  ]

  # n8n sends RCON commands to the Minecraft server.
  cluster_egress = [
    {
      name         = "n8n-to-minecraft-rcon"
      port         = var.minecraft_rcon_port
      pod_labels   = { "app.kubernetes.io/name" = "n8n" }
      to_namespace = var.minecraft_namespace
    },
  ]

  # HTTPS only (Discord webhooks, APIs, community node installs).
  internet_egress = [
    {
      name       = "n8n"
      pod_labels = { "app.kubernetes.io/name" = "n8n" }
    },
  ]

  # n8n and its task runner talk over localhost inside the pod.
  allow_same_namespace_egress = false
}

module "netpol_couchdb" {
  source    = "./security/app-network-policy"
  namespace = module.couchdb.namespace

  ingress = [
    {
      # Only the Tailscale proxy pod for the couchdb ingress, not every pod
      # in the tailscale namespace.
      name           = "couchdb-from-tailscale"
      port           = 5984
      pod_labels     = { "app.kubernetes.io/name" = "couchdb" }
      from_namespace = "tailscale"
      from_pod_labels = {
        "tailscale.com/managed"            = "true"
        "tailscale.com/parent-resource-ns" = module.couchdb.namespace
      }
    },
    {
      # The init Job creates the database and the sync user.
      name            = "couchdb-from-init"
      port            = 5984
      pod_labels      = { "app.kubernetes.io/name" = "couchdb" }
      from_namespace  = module.couchdb.namespace
      from_pod_labels = { "app.kubernetes.io/name" = "couchdb-init" }
    },
  ]

  cluster_egress = [
    {
      name          = "init-to-couchdb"
      port          = 5984
      pod_labels    = { "app.kubernetes.io/name" = "couchdb-init" }
      to_namespace  = module.couchdb.namespace
      to_pod_labels = { "app.kubernetes.io/name" = "couchdb" }
    },
  ]

  # CouchDB itself gets DNS only: no internet, no LAN, no other pods. That
  # also stops a replication job from reaching anything outside.
  allow_same_namespace_egress = false
}

module "netpol_minecraft" {
  source    = "./security/app-network-policy"
  namespace = module.minecraft.namespace

  # The game ports, from anywhere. The router forwards the same four.
  public_ingress = [
    {
      name       = "minecraft-java"
      port       = 25565
      pod_labels = { "app.kubernetes.io/name" = "minecraft" }
    },
    {
      name       = "minecraft-bedrock"
      port       = 19132
      protocol   = "UDP"
      pod_labels = { "app.kubernetes.io/name" = "minecraft" }
    },
    {
      name       = "minecraft-bedrock-signal"
      port       = 19132
      pod_labels = { "app.kubernetes.io/name" = "minecraft" }
    },
    {
      name       = "minecraft-voice"
      port       = 24454
      protocol   = "UDP"
      pod_labels = { "app.kubernetes.io/name" = "minecraft" }
    },
  ]

  ingress = [
    {
      name            = "minecraft-rcon-from-n8n"
      port            = var.minecraft_rcon_port
      pod_labels      = { "app.kubernetes.io/name" = "minecraft" }
      from_namespace  = module.n8n.namespace
      from_pod_labels = { "app.kubernetes.io/name" = "n8n" }
    },
    {
      name            = "minecraft-metrics-from-prometheus"
      port            = 9150
      pod_labels      = { "app.kubernetes.io/name" = "minecraft" }
      from_namespace  = local.monitoring_namespace
      from_pod_labels = local.monitoring_pods.prometheus
    },
  ]

  # HTTPS only: plugin and Paper downloads, Mojang and Xbox logins, the
  # Discord webhook. Plugins are third-party code, so the LAN, TrueNAS and
  # the rest of the cluster stay closed.
  internet_egress = [
    {
      name       = "minecraft"
      pod_labels = { "app.kubernetes.io/name" = "minecraft" }
    },
  ]

  allow_same_namespace_egress = false
}

module "netpol_blackbox_exporter" {
  source    = "./security/app-network-policy"
  namespace = kubernetes_namespace_v1.blackbox_exporter.metadata[0].name

  # Only Prometheus calls the exporter's /probe endpoint.
  ingress = [
    {
      name            = "blackbox-from-prometheus"
      port            = 9115
      pod_labels      = { "app.kubernetes.io/name" = "prometheus-blackbox-exporter" }
      from_namespace  = local.monitoring_namespace
      from_pod_labels = local.monitoring_pods.prometheus
    },
  ]

  # The probes go out to the sites' public (Cloudflare) addresses on 443 and
  # to the Minecraft port on the home address, the real user path. The LAN
  # stays unreachable.
  internet_egress = [
    {
      name       = "blackbox-exporter"
      pod_labels = { "app.kubernetes.io/name" = "prometheus-blackbox-exporter" }
      ports      = [443, 25565]
    },
  ]

  allow_same_namespace_egress = false

  depends_on = [module.uptime]
}

# ---------------------------------------------------------------------------
# crowdsec: only the Traefik bouncer and CrowdSec itself may connect
# ---------------------------------------------------------------------------

# LAPI and agents. The AppSec pods are excluded here and get their own,
# stricter policy below.
resource "kubernetes_network_policy_v1" "crowdsec_ingress" {
  metadata {
    name      = "crowdsec-ingress"
    namespace = "crowdsec"
  }

  spec {
    pod_selector {
      match_expressions {
        key      = "type"
        operator = "NotIn"
        values   = ["appsec"]
      }
    }

    policy_types = ["Ingress"]

    # Traefik bouncer -> LAPI
    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "traefik"
          }
        }
      }

      ports {
        port     = "8080"
        protocol = "TCP"
      }
    }

    # Agents -> LAPI, and any other traffic between CrowdSec pods.
    ingress {
      from {
        pod_selector {}
      }
    }

    # Prometheus -> LAPI metrics (ServiceMonitor crowdsec-service).
    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = local.monitoring_namespace
          }
        }

        pod_selector {
          match_labels = local.monitoring_pods.prometheus
        }
      }

      ports {
        port     = "6060"
        protocol = "TCP"
      }
    }
  }

  depends_on = [module.crowdsec]
}

# AppSec: port 7422 only from Traefik (the bouncer plugin), metrics only from
# Prometheus. Other CrowdSec pods have no reason to call it.
resource "kubernetes_network_policy_v1" "crowdsec_appsec_ingress" {
  metadata {
    name      = "crowdsec-appsec-ingress"
    namespace = "crowdsec"
  }

  spec {
    pod_selector {
      match_labels = {
        "k8s-app" = "crowdsec"
        "type"    = "appsec"
      }
    }

    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "traefik"
          }
        }
      }

      ports {
        port     = "7422"
        protocol = "TCP"
      }
    }

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = local.monitoring_namespace
          }
        }

        pod_selector {
          match_labels = local.monitoring_pods.prometheus
        }
      }

      ports {
        port     = "6060"
        protocol = "TCP"
      }
    }
  }

  depends_on = [module.crowdsec]
}

# ---------------------------------------------------------------------------
# monitoring: protect the data stores and the UI
# ---------------------------------------------------------------------------

locals {
  monitoring_namespace = kubernetes_namespace_v1.monitoring.metadata[0].name

  # Verify with: kubectl get pods -n monitoring --show-labels
  monitoring_pods = {
    grafana      = { "app.kubernetes.io/name" = "grafana" }
    alloy        = { "app.kubernetes.io/name" = "alloy" }
    prometheus   = { prometheus = "prometheus" }
    alertmanager = { alertmanager = "main" }
    loki = {
      "app.kubernetes.io/name"      = "loki"
      "app.kubernetes.io/component" = "single-binary"
    }
  }
}

resource "kubernetes_network_policy_v1" "monitoring_grafana" {
  metadata {
    name      = "grafana-ingress"
    namespace = local.monitoring_namespace
  }

  spec {
    pod_selector {
      match_labels = local.monitoring_pods.grafana
    }

    policy_types = ["Ingress"]

    # Users reach Grafana through Traefik; Prometheus may scrape it.
    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "traefik"
          }
        }
      }

      from {
        pod_selector {
          match_labels = local.monitoring_pods.prometheus
        }
      }

      ports {
        port     = "3000"
        protocol = "TCP"
      }
    }
  }

  depends_on = [module.grafana]
}

resource "kubernetes_network_policy_v1" "monitoring_loki" {
  metadata {
    name      = "loki-ingress"
    namespace = local.monitoring_namespace
  }

  spec {
    pod_selector {
      match_labels = local.monitoring_pods.loki
    }

    policy_types = ["Ingress"]

    # Loki runs with auth_enabled = false, so anything that can reach it can
    # read and write every log. Only these clients may connect.
    ingress {
      from {
        pod_selector {
          match_labels = local.monitoring_pods.grafana
        }
      }

      from {
        pod_selector {
          match_labels = local.monitoring_pods.alloy
        }
      }

      from {
        pod_selector {
          match_labels = local.monitoring_pods.prometheus
        }
      }

      ports {
        port     = "3100"
        protocol = "TCP"
      }
    }

    # Loki's own components (HTTP, gRPC, memberlist) may reach each other.
    ingress {
      from {
        pod_selector {
          match_labels = local.monitoring_pods.loki
        }
      }
    }
  }

  depends_on = [module.loki]
}

resource "kubernetes_network_policy_v1" "monitoring_prometheus" {
  metadata {
    name      = "prometheus-ingress"
    namespace = local.monitoring_namespace
  }

  spec {
    pod_selector {
      match_labels = local.monitoring_pods.prometheus
    }

    policy_types = ["Ingress"]

    # Grafana queries Prometheus; Prometheus may scrape itself.
    ingress {
      from {
        pod_selector {
          match_labels = local.monitoring_pods.grafana
        }
      }

      from {
        pod_selector {
          match_labels = local.monitoring_pods.prometheus
        }
      }

      ports {
        port     = "9090"
        protocol = "TCP"
      }
    }
  }

  depends_on = [module.prometheus]
}

resource "kubernetes_network_policy_v1" "monitoring_alloy" {
  metadata {
    name      = "alloy-ingress"
    namespace = local.monitoring_namespace
  }

  spec {
    pod_selector {
      match_labels = local.monitoring_pods.alloy
    }

    policy_types = ["Ingress"]

    # Only Prometheus, for the metrics. Alloy fetches the logs itself.
    ingress {
      from {
        pod_selector {
          match_labels = local.monitoring_pods.prometheus
        }
      }

      ports {
        port     = "12345"
        protocol = "TCP"
      }
    }
  }

  depends_on = [module.alloy]
}

resource "kubernetes_network_policy_v1" "monitoring_alertmanager" {
  metadata {
    name      = "alertmanager-ingress"
    namespace = local.monitoring_namespace
  }

  spec {
    pod_selector {
      match_labels = local.monitoring_pods.alertmanager
    }

    policy_types = ["Ingress"]

    # Prometheus sends alerts to and scrapes Alertmanager. Grafana sends the
    # alerts of its own rules (contact point "Loki Alertmanager").
    ingress {
      from {
        pod_selector {
          match_labels = local.monitoring_pods.prometheus
        }
      }

      from {
        pod_selector {
          match_labels = local.monitoring_pods.grafana
        }
      }

      ports {
        port     = "9093"
        protocol = "TCP"
      }
    }

    # Alertmanager cluster gossip, in case replicas are raised above 1.
    ingress {
      from {
        pod_selector {
          match_labels = local.monitoring_pods.alertmanager
        }
      }
    }
  }

  depends_on = [module.alertmanager]
}