terraform {
  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "3.2.1"
    }

    helm = {
      source  = "hashicorp/helm"
      version = "3.3.0"
    }

    time = {
      source  = "hashicorp/time"
      version = "0.14.2"
    }
  }
}

locals {
  kubeconfig = yamldecode(
    file(var.kubeconfig_path)
  )

  # The router forwards the Minecraft ports to this address.
  minecraft_ip = "192.168.68.182"
}

resource "kubernetes_namespace_v1" "monitoring" {
  metadata {
    name = "monitoring"

    labels = {
      "pod-security.kubernetes.io/enforce" = "baseline"
      "pod-security.kubernetes.io/audit"   = "restricted"
      "pod-security.kubernetes.io/warn"    = "restricted"
    }
  }
}

resource "kubernetes_namespace_v1" "node_exporter" {
  metadata {
    name = "node-exporter"

    # node-exporter reads host /proc and /sys and uses the host network.
    labels = {
      "pod-security.kubernetes.io/enforce" = "privileged"
      "pod-security.kubernetes.io/audit"   = "privileged"
      "pod-security.kubernetes.io/warn"    = "privileged"
    }
  }
}

resource "kubernetes_namespace_v1" "kube_state_metrics" {
  metadata {
    name = "kube-state-metrics"

    labels = {
      "pod-security.kubernetes.io/enforce" = "baseline"
      "pod-security.kubernetes.io/audit"   = "restricted"
      "pod-security.kubernetes.io/warn"    = "restricted"
    }
  }
}

resource "kubernetes_namespace_v1" "blackbox_exporter" {
  metadata {
    name = "blackbox-exporter"

    # The exporter runs as non-root with all capabilities dropped.
    labels = {
      "pod-security.kubernetes.io/enforce" = "restricted"
      "pod-security.kubernetes.io/audit"   = "restricted"
      "pod-security.kubernetes.io/warn"    = "restricted"
    }
  }
}

provider "kubernetes" {
  host = local.kubeconfig.clusters[0].cluster.server

  cluster_ca_certificate = base64decode(
    local.kubeconfig.clusters[0].cluster["certificate-authority-data"]
  )

  client_certificate = base64decode(
    local.kubeconfig.users[0].user["client-certificate-data"]
  )

  client_key = base64decode(
    local.kubeconfig.users[0].user["client-key-data"]
  )
}

provider "helm" {
  kubernetes = {
    host = local.kubeconfig.clusters[0].cluster.server

    cluster_ca_certificate = base64decode(
      local.kubeconfig.clusters[0].cluster["certificate-authority-data"]
    )

    client_certificate = base64decode(
      local.kubeconfig.users[0].user["client-certificate-data"]
    )

    client_key = base64decode(
      local.kubeconfig.users[0].user["client-key-data"]
    )
  }
}

module "cilium" {
  source = "./networking/cilium"
}

module "metallb" {
  source = "./networking/metallb"

  service_ips = {
    minecraft = local.minecraft_ip
  }

  depends_on = [
    module.cilium
  ]
}

module "cert_manager" {
  source = "./security/cert-manager"

  cert_manager_version = "1.21.2"
  kubeconfig_path      = var.kubeconfig_path

  cloudflare_api_token = var.cloudflare_api_token
  cloudflare_zone      = var.cloudflare_zone
  acme_email           = var.acme_email
}

module "traefik" {
  source = "./services/traefik"

  ingress_ip = "192.168.68.190"
  domain     = "bramwesel.me"

  crowdsec_bouncer_key = var.crowdsec_bouncer_key

  coraza_engine_mode = "On"

  depends_on = [
    module.metallb,
    module.cert_manager,
    module.crowdsec
  ]
}

module "truenas_csi" {
  source = "./storage/truenas-csi"

  truenas_host           = var.truenas_ip
  truenas_pool           = "Storage"
  truenas_api_key        = var.truenas_api_key
  insecure_skip_tls      = var.truenas_insecure_skip_tls
  truenas_ca_certificate = var.truenas_ca_bundle
  postrender_runtime     = var.postrender_runtime

  iscsi_chap_user   = var.truenas_iscsi_chap_user
  iscsi_chap_secret = var.truenas_iscsi_chap_secret

  depends_on = [
    module.cilium
  ]
}

module "crowdsec" {
  source = "./security/crowdsec"

  crowdsec_bouncer_key = var.crowdsec_bouncer_key
  postrender_runtime   = var.postrender_runtime

  depends_on = [
    module.truenas_csi
  ]
}

module "test_app" {
  source = "./services/test-app"

  count = var.enable_test_app ? 1 : 0

  hostname = "whoami.bramwesel.me"

  depends_on = [
    module.traefik
  ]
}

module "prometheus_operator" {
  source = "./observability/prometheus-operator"

  namespace = kubernetes_namespace_v1.monitoring.metadata[0].name

  chart_version = "92.11.0"
}

module "node_exporter" {
  source = "./observability/node-exporter"

  namespace     = kubernetes_namespace_v1.node_exporter.metadata[0].name
  chart_version = "4.59.0"

  depends_on = [
    module.prometheus_operator
  ]
}

module "kube_state_metrics" {
  source = "./observability/kube-state-metrics"

  namespace     = kubernetes_namespace_v1.kube_state_metrics.metadata[0].name
  chart_version = "8.6.0"

  depends_on = [
    module.prometheus_operator
  ]
}

module "prometheus" {
  source = "./observability/prometheus"

  namespace      = kubernetes_namespace_v1.monitoring.metadata[0].name
  retention      = "7d"
  retention_size = "15GB"
  storage_size   = "20Gi"

  depends_on = [
    module.prometheus_operator,
    module.node_exporter,
    module.kube_state_metrics,
    module.alertmanager
  ]
}

module "alertmanager" {
  source = "./observability/alertmanager"

  namespace = kubernetes_namespace_v1.monitoring.metadata[0].name

  replicas     = 1
  retention    = "120h"
  storage_size = "1Gi"

  ntfy_url = "http://ntfy.ntfy.svc.cluster.local/alerts?template=alertmanager"

  ntfy_alertmanager_token = var.ntfy_alertmanager_token

  # Critical alerts by email and the Watchdog dead man's switch. Each stays
  # off until its values are set in secrets.auto.tfvars.
  alert_email_to        = var.alert_email_to
  alert_email_from      = var.alert_email_from
  smtp_password         = var.alertmanager_smtp_password
  healthchecks_ping_url = var.healthchecks_ping_url

  depends_on = [
    module.prometheus_operator,
    module.ntfy
  ]
}

module "prometheus_rules" {
  source = "./observability/prometheus-rules"

  namespace = kubernetes_namespace_v1.monitoring.metadata[0].name

  depends_on = [
    module.prometheus_operator,
    module.prometheus,
    module.alertmanager
  ]
}

# Uptime checks of the public sites through Cloudflare, and the Watchdog
# alert for the dead man's switch.
module "uptime" {
  source = "./observability/uptime"

  namespace     = kubernetes_namespace_v1.blackbox_exporter.metadata[0].name
  chart_version = "12.1.1"

  sites = {
    grafana   = "https://grafana.bramwesel.me/"
    immich    = "https://immich.bramwesel.me/"
    navidrome = "https://navidrome.bramwesel.me/"
    ntfy      = "https://ntfy.bramwesel.me/"
    downtify  = "https://downtify.bramwesel.me/"
  }

  minecraft_address = "${var.minecraft_hostname}:25565"

  depends_on = [
    module.prometheus_operator,
    module.prometheus,
    module.alertmanager
  ]
}

module "grafana" {
  source = "./observability/grafana"

  namespace      = kubernetes_namespace_v1.monitoring.metadata[0].name
  hostname       = "grafana.bramwesel.me"
  chart_version  = "13.2.8"
  admin_password = var.grafana_admin_password

  depends_on = [
    module.prometheus,
    module.loki
  ]
}

module "grafana_dashboards" {
  source = "./observability/grafana-dashboards"

  namespace = kubernetes_namespace_v1.monitoring.metadata[0].name

  depends_on = [
    module.grafana
  ]
}

module "ntfy" {
  source = "./services/ntfy"

  hostname = "ntfy.bramwesel.me"

  ntfy_client_password_hash       = var.ntfy_client_password_hash
  ntfy_alertmanager_password_hash = var.ntfy_alertmanager_password_hash
  ntfy_alertmanager_token         = var.ntfy_alertmanager_token

  depends_on = [
    module.traefik,
    module.truenas_csi
  ]
}

module "loki" {
  source = "./observability/loki"

  namespace          = kubernetes_namespace_v1.monitoring.metadata[0].name
  storage_class_name = "truenas-nfs-loki"
  storage_size       = "10Gi"
  retention_period   = "168h"

  depends_on = [
    module.truenas_csi
  ]
}

module "alloy" {
  source = "./observability/alloy"

  namespace = kubernetes_namespace_v1.monitoring.metadata[0].name

  depends_on = [
    module.loki
  ]
}

module "navidrome" {
  source = "./services/navidrome"

  navidrome_data_path  = var.navidrome_data_path
  navidrome_music_path = var.navidrome_music_path
  hostname             = "navidrome.bramwesel.me"

  storage_server_ip = var.truenas_ip

  depends_on = [
    module.traefik,
    module.truenas_csi
  ]
}

module "tailscale_operator" {
  source = "./security/tailscale-operator"

  oauth_client_id     = var.tailscale_oauth_client_id
  oauth_client_secret = var.tailscale_oauth_client_secret

  chart_version = "1.104.7"

  depends_on = [
    module.cilium
  ]
}

module "infisical" {
  source = "./services/infisical"

  namespace = "infisical"

  site_url = "https://infisical.tail1e7df1.ts.net"

  tailscale_hostname = "infisical"

  chart_version = "1.12.0"

  storage_class_name = "truenas-nfs-postgres"

  postgres_storage_size = "10Gi"
  redis_storage_size    = "2Gi"

  postgres_image = "postgres:16.16-bookworm"
  redis_image    = "redis:7.4.12-bookworm"

  infisical_image_tag = "v0.167.0"

  encryption_key          = var.infisical_encryption_key
  auth_secret             = var.infisical_auth_secret
  postgres_admin_password = var.infisical_postgres_admin_password
  postgres_password       = var.infisical_postgres_password
  redis_password          = var.infisical_redis_password
  smtp_username           = var.infisical_smtp_username
  smtp_password           = var.infisical_smtp_password

  depends_on = [
    module.tailscale_operator,
    module.truenas_csi
  ]
}

module "downtify" {
  source = "./services/downtify"

  storage_server_ip = var.truenas_ip
  music_path        = var.downtify_music_path
  data_path         = var.downtify_data_path
  hostname          = "downtify.bramwesel.me"

  depends_on = [
    module.traefik,
    module.truenas_csi
  ]
}

module "immich" {
  source = "./services/immich"

  storage_server_ip = var.truenas_ip

  immich_media_path    = var.immich_media_path
  immich_postgres_path = var.immich_postgres_path

  postgres_on_iscsi = true

  db_password = var.immich_db_password

  hostname = "immich.bramwesel.me"

  uid = 3000
  gid = 3000

  depends_on = [
    module.traefik,
    module.truenas_csi
  ]
}

module "n8n" {
  source = "./services/n8n"

  n8n_version = "3.5.6"

  tailscale_hostname = "n8n"
  tailnet_domain     = "tail1e7df1.ts.net"

  # Existing n8n 2.41.4 data, copied once onto the new iSCSI volume. The
  # dataset itself is only read. Set to null after a successful import.
  storage_server_ip = var.truenas_ip
  import_path       = var.n8n_import_path

  encryption_key     = var.n8n_encryption_key
  runners_auth_token = var.n8n_runners_auth_token

  depends_on = [
    module.tailscale_operator,
    module.truenas_csi
  ]
}

module "couchdb" {
  source = "./services/couchdb"

  couchdb_version = "3.5.3"

  tailscale_hostname = "couchdb"
  tailnet_domain     = "tail1e7df1.ts.net"

  database      = "obsidian"
  sync_username = "obsidian"

  admin_username = var.couchdb_admin_username
  admin_password = var.couchdb_admin_password
  couchdb_secret = var.couchdb_secret
  sync_password  = var.couchdb_sync_password

  depends_on = [
    module.tailscale_operator,
    module.truenas_csi
  ]
}

module "minecraft" {
  source = "./services/minecraft"

  namespace = var.minecraft_namespace

  level_name = var.minecraft_level_name
  motd       = var.minecraft_motd
  ops        = var.minecraft_ops

  # Only the operators can join until BackpackPlus is tested on 26.3 (see
  # docs/services.md). Then remove this line to open the server.
  ops_only = true

  # The End stays closed until it is opened on purpose.
  allow_end = false

  public_hostname  = var.minecraft_hostname
  load_balancer_ip = local.minecraft_ip
  nodes            = ["talos-odh-c30", "talos-vwp-9t2"]

  rcon_port                = var.minecraft_rcon_port
  rcon_password            = var.minecraft_rcon_password
  grim_discord_webhook_url = var.minecraft_grim_discord_webhook_url
  banned_players           = var.minecraft_banned_players
  banned_ips               = var.minecraft_banned_ips

  depends_on = [
    module.metallb,
    module.truenas_csi
  ]
}
