resource "kubernetes_namespace_v1" "crowdsec" {
  metadata {
    name = var.namespace

    labels = {
      # The CrowdSec agent reads host /var/log through hostPath.
      # Kubernetes Pod Security therefore needs this namespace to
      # allow the host-level access required by the agent.
      "pod-security.kubernetes.io/enforce" = "privileged"
      "pod-security.kubernetes.io/audit"   = "privileged"
      "pod-security.kubernetes.io/warn"    = "privileged"
    }
  }
}

locals {
  # AppSec phase A: detect only. These scenarios would ban an IP on AppSec
  # events; in simulation their alerts are logged but LAPI creates no
  # decisions. Only crowdsec-appsec-outofband is installed (by the
  # crs-4.31 collection); the others are listed so a later collection
  # cannot start banning by surprise.
  appsec_simulation = yamlencode({
    simulation = false
    exclusions = [
      "crowdsecurity/crowdsec-appsec-outofband",
      "crowdsecurity/crowdsec-appsec-inband",
      "crowdsecurity/appsec-vpatch",
      "crowdsecurity/appsec-native",
    ]
  })
}

# Mounted only into the AppSec pod (the chart's config."simulation.yaml"
# would also go to the agents and LAPI and restart them).
resource "kubernetes_config_map_v1" "appsec_simulation" {
  metadata {
    name      = "crowdsec-appsec-simulation"
    namespace = kubernetes_namespace_v1.crowdsec.metadata[0].name
  }

  data = {
    "simulation.yaml" = local.appsec_simulation
  }
}

resource "helm_release" "crowdsec" {
  name = "crowdsec"

  repository = "https://crowdsecurity.github.io/helm-charts"
  chart      = "crowdsec"
  version    = var.crowdsec_version

  namespace = kubernetes_namespace_v1.crowdsec.metadata[0].name

  create_namespace = false

  wait    = true
  atomic  = true
  timeout = 600

  # Works around crowdsecurity/helm-charts issue #366: the chart hardcodes a
  # 50Mi memory limit on the wait-for-lapi-and-register init container (agent
  # DaemonSet and AppSec Deployment), which made cscli hang after node
  # reboots. The post-renderer raises both limits to 256Mi. Remove it when
  # the issue is fixed upstream.
  postrender = {
    binary_path = var.postrender_runtime == "pwsh" ? "pwsh" : "bash"
    args = var.postrender_runtime == "pwsh" ? [
      "-NoLogo",
      "-NoProfile",
      "-NonInteractive",
      "-File",
      "${path.module}/postrender-crowdsec.ps1"
      ] : [
      "${path.module}/postrender-crowdsec.sh"
    ]
  }

  values = [
    yamlencode({
      # Talos uses containerd.
      # CrowdSec's Kubernetes documentation specifically calls this
      # out for Kubernetes container logs.
      container_runtime = "containerd"

      # LAPI's config.yaml.local. The chart's default for this key holds the
      # auto_registration block the agents need to register; it is repeated
      # here unchanged, because setting the key replaces the chart default.
      #
      # db_config.flush: alerts as before (5000 items, 7 days, the values LAPI
      # already used), plus auto-delete of machines and bouncers not seen for
      # 7 days. Every new agent pod registers a new machine and every new
      # Traefik pod IP a new bouncer, so these piled up. 7 days keeps the
      # registration of a node that is down for a weekend. Machines that
      # still have alerts and bouncers that never pulled are not deleted.
      config = {
        "config.yaml.local" = yamlencode({
          api = {
            server = {
              auto_registration = {
                enabled = true
                # Expanded by CrowdSec from the pod environment.
                token = "$${REGISTRATION_TOKEN}"
                allowed_ranges = [
                  "127.0.0.1/32",
                  "192.168.0.0/16",
                  "10.0.0.0/8",
                  "172.16.0.0/12",
                ]
              }
            }
          }

          db_config = {
            flush = {
              max_items = 5000
              max_age   = "7d"

              agents_autodelete = {
                login_password = "7d"
              }

              bouncers_autodelete = {
                api_key = "7d"
              }
            }
          }
        })
      }

      lapi = {
        env = [
          {
            name = "BOUNCER_KEY_traefik"

            valueFrom = {
              secretKeyRef = {
                name = kubernetes_secret_v1.bouncer_key.metadata[0].name
                key  = "BOUNCER_KEY_traefik"
              }
            }
          }
        ]


        enabled  = true
        replicas = 1

        persistentVolume = {
          data = {
            enabled          = true
            accessModes      = ["ReadWriteOnce"]
            storageClassName = var.storage_class_name
            size             = var.data_size
          }

          config = {
            enabled          = true
            accessModes      = ["ReadWriteOnce"]
            storageClassName = var.storage_class_name
            size             = var.config_size
          }
        }

        service = {
          type = "ClusterIP"
        }

        # Scraped by Prometheus (alerts, decisions, bouncer and machine
        # metrics). The network policy allows Prometheus on 6060.
        metrics = {
          enabled = true

          serviceMonitor = {
            enabled = true

            additionalLabels = {
              release = "prometheus-operator"
            }
          }

          podMonitor = {
            enabled = false
          }
        }
      }

      agent = {
        enabled      = true
        isDeployment = false

        # Read logs from Traefik pods. /var/log/containers holds symlinks, so
        # inotify misses log rotation; polling keeps following the new file.
        acquisition = [
          {
            namespace            = "traefik"
            podName              = "traefik-*"
            program              = "traefik"
            poll_without_inotify = true
          }
        ]

        env = [
          {
            name  = "COLLECTIONS"
            value = "crowdsecurity/traefik"
          }
        ]

        # The agent needs host /var/log to read Kubernetes container logs.
        hostVarLog = true

        metrics = {
          enabled = true

          serviceMonitor = {
            enabled = false
          }

          podMonitor = {
            enabled = false
          }
        }
      }

      # AppSec phase A: the AppSec component inspects every request the
      # Traefik bouncer forwards (port 7422), with the OWASP CRS 4.31 rules
      # out-of-band only. The crowdsecurity/crs-4.31 appsec-config has no
      # in-band rules and no hooks, so AppSec answers every request with
      # "allow" before running CRS: nothing is blocked. Out-of-band matches
      # become alerts without decisions (SendAlert), and the scenario that
      # would ban on them runs in simulation (see appsec_simulation).
      # Virtual patching (crowdsecurity/appsec-default) is not installed or
      # referenced, so its in-band rules never load.
      appsec = {
        enabled  = true
        replicas = 1

        acquisitions = [
          {
            source         = "appsec"
            listen_addr    = "0.0.0.0:7422"
            path           = "/"
            appsec_configs = ["crowdsecurity/crs-4.31"]
            # Out-of-band CRS work runs on the same routine as the next
            # request's in-band answer; two keep one slow body from holding
            # up other requests.
            routines = 2
            labels = {
              type = "appsec"
            }
          }
        ]

        env = [
          {
            name  = "COLLECTIONS"
            value = "crowdsecurity/crs-4.31"
          }
        ]

        # Chart default: 500m CPU and 250Mi memory (requests and limits).
        # Our traffic is about 0.2 requests/s (baseline 13-15 Dec), and CRS
        # out-of-band costs about 2 ms CPU per request (CrowdSec benchmark),
        # so 100m is plenty. Memory holds the compiled CRS rule set, so the
        # limit is higher than the chart's. Revisit after the 24 h check.
        resources = {
          requests = {
            cpu    = "100m"
            memory = "256Mi"
          }
          limits = {
            # null removes the chart's 500m CPU limit (Helm merges maps).
            cpu    = null
            memory = "512Mi"
          }
        }

        podAnnotations = {
          "checksum/simulation" = sha256(local.appsec_simulation)
        }

        extraVolumes = [
          {
            name = "appsec-simulation"
            configMap = {
              name = kubernetes_config_map_v1.appsec_simulation.metadata[0].name
            }
          }
        ]

        extraVolumeMounts = [
          {
            name      = "appsec-simulation"
            mountPath = "/etc/crowdsec/simulation.yaml"
            subPath   = "simulation.yaml"
            readOnly  = true
          }
        ]

        metrics = {
          enabled = true

          serviceMonitor = {
            enabled = true

            additionalLabels = {
              release = "prometheus-operator"
            }
          }

          podMonitor = {
            enabled = false
          }
        }
      }
    })
  ]

  depends_on = [
    kubernetes_namespace_v1.crowdsec,
    kubernetes_secret_v1.bouncer_key,
    kubernetes_config_map_v1.appsec_simulation
  ]
}

resource "kubernetes_secret_v1" "bouncer_key" {
  metadata {
    name      = "crowdsec-keys"
    namespace = kubernetes_namespace_v1.crowdsec.metadata[0].name
  }

  type = "Opaque"

  data_wo = {
    "BOUNCER_KEY_traefik" = var.crowdsec_bouncer_key
  }

  data_wo_revision = parseint(substr(sha256(var.crowdsec_bouncer_key), 0, 8), 16)
}