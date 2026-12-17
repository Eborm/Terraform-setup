# Uptime monitoring for the public sites, plus the Watchdog alert.
#
# The blackbox exporter requests each site's public URL, so the probe takes
# the real user path: DNS, Cloudflare, the router, MetalLB, Traefik and its
# middlewares. Prometheus scrapes it through one Probe per site (created by
# the chart) and evaluates the rules below. Minecraft gets a TCP connection
# to its public address instead.
#
# Watchdog always fires. Alertmanager forwards it to an external dead man's
# switch (healthchecks.io), which notifies when it stops arriving: cluster,
# Prometheus, Alertmanager, power or internet down.

locals {
  # Every Probe and rule must carry this label: the Prometheus CR selects
  # Probes and PrometheusRules by it.
  release_label = { release = "prometheus-operator" }

  # Probes from this namespace get job="probe/<namespace>/<probe name>".
  probe_job = "probe/${var.namespace}/.*"

  # The Minecraft probe has its own alert, so SiteDown leaves it out.
  minecraft_target = "minecraft"

  rules = [
    {
      alert = "SiteDown"
      # probe_success is 0 when the request fails, times out or ends (after
      # redirects) in anything other than 2xx.
      expr = "probe_success{job=~\"${local.probe_job}\",target!=\"${local.minecraft_target}\"} == 0"
      for  = "2m"
      labels = {
        severity = "critical"
      }
      annotations = {
        summary     = "{{ $labels.target }} is down"
        description = "{{ $labels.instance }} has failed its uptime check (no 2xx after redirects, or no answer) for 2 minutes. Last HTTP status: see probe_http_status_code."
      }
    },
    {
      alert = "MinecraftDown"
      # Longer than SiteDown: a restart loads the plugins and the world first.
      expr = "probe_success{job=~\"${local.probe_job}\",target=\"${local.minecraft_target}\"} == 0"
      for  = "5m"
      labels = {
        severity = "critical"
      }
      annotations = {
        summary     = "Minecraft is down"
        description = "{{ $labels.instance }} has not accepted a TCP connection for 5 minutes. Check the pod, then the DNS record (does it still match the home address?) and the router's port forward."
      }
    },
    {
      alert = "AllSitesForbidden"
      # Every probed site answers 403: most likely the CrowdSec bouncer
      # blocking all traffic (LAPI unreachable for about 5 minutes), or our
      # own address banned. SiteDown is inhibited while this fires.
      expr = "count(probe_http_status_code{job=~\"${local.probe_job}\"} == 403) == count(probe_http_status_code{job=~\"${local.probe_job}\"})"
      for  = "2m"
      labels = {
        severity = "critical"
      }
      annotations = {
        summary     = "All public sites return 403"
        description = "Every probed site has answered 403 for 2 minutes. Check CrowdSec LAPI (the bouncer blocks all traffic when it cannot fetch decisions) and whether the home address is banned (cscli decisions list)."
      }
    },
    {
      alert = "Watchdog"
      # Always firing. Alertmanager sends it to the dead man's switch only.
      expr = "vector(1)"
      labels = {
        severity = "none"
      }
      annotations = {
        summary     = "Alerting pipeline heartbeat"
        description = "Always firing. If the dead man's switch stops receiving it, Prometheus, Alertmanager or the cluster is down."
      }
    },
  ]
}

resource "helm_release" "blackbox_exporter" {
  name       = "blackbox-exporter"
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "prometheus-blackbox-exporter"
  version    = var.chart_version
  namespace  = var.namespace

  create_namespace = false

  wait    = true
  atomic  = true
  timeout = 300

  values = [
    yamlencode({
      # Short names: Deployment/Service "blackbox-exporter", Probes
      # "blackbox-exporter-<site>". The pod label app.kubernetes.io/name stays
      # "prometheus-blackbox-exporter" (used by the network policy).
      fullnameOverride = "blackbox-exporter"

      config = {
        modules = {
          http_2xx = {
            prober  = "http"
            timeout = "10s"

            http = {
              # Grafana and Navidrome redirect to their login page; the final
              # answer must be 2xx.
              follow_redirects      = true
              preferred_ip_protocol = "ip4"
              valid_http_versions   = ["HTTP/1.1", "HTTP/2.0"]
              fail_if_not_ssl       = true

              # A plain name, so the probes are easy to find in Traefik's
              # access log and are not mistaken for a scanner.
              headers = {
                User-Agent = "homelab-uptime-probe"
              }
            }
          }

          tcp_connect = {
            prober  = "tcp"
            timeout = "10s"

            tcp = {
              preferred_ip_protocol = "ip4"
            }
          }
        }
      }

      resources = {
        requests = {
          cpu    = "10m"
          memory = "32Mi"
        }
        limits = {
          memory = "64Mi"
        }
      }

      probe = {
        enabled = true

        defaults = {
          labels        = local.release_label
          module        = "http_2xx"
          interval      = var.probe_interval
          scrapeTimeout = "15s"
        }

        targets = concat(
          [
            for name, url in var.sites : {
              name = name
              url  = url
            }
          ],
          var.minecraft_address == null ? [] : [
            {
              name   = local.minecraft_target
              url    = var.minecraft_address
              module = "tcp_connect"
            }
          ]
        )
      }

      prometheusRule = {
        enabled          = true
        additionalLabels = local.release_label
        rules            = local.rules
      }
    })
  ]
}
