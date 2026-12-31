
locals {
  cloudflare_ip_ranges = [
    # Cloudflare IPv4
    "103.21.244.0/22",
    "103.22.200.0/22",
    "103.31.4.0/22",
    "104.16.0.0/13",
    "104.24.0.0/14",
    "108.162.192.0/18",
    "131.0.72.0/22",
    "141.101.64.0/18",
    "162.158.0.0/15",
    "172.64.0.0/13",
    "173.245.48.0/20",
    "188.114.96.0/20",
    "190.93.240.0/20",
    "197.234.240.0/22",
    "198.41.128.0/17",

    # Cloudflare IPv6
    "2400:cb00::/32",
    "2606:4700::/32",
    "2803:f800::/32",
    "2405:b500::/32",
    "2405:8100::/32",
    "2a06:98c0::/29",
    "2c0f:f248::/32",
  ]

  # Traefik plugins, loaded as local plugins so Traefik itself never
  # contacts plugins.traefik.io. The map keys are the plugin names the
  # Middlewares use (spec.plugin.bouncer, spec.plugin.coraza). sha256 is the
  # hash of the archive at
  # https://plugins.traefik.io/public/download/<module>/<version>.
  # To update a plugin, change version and sha256 together.
  traefik_plugins = {
    bouncer = {
      module  = "github.com/maxlerebourg/crowdsec-bouncer-traefik-plugin"
      version = "v1.8.5"
      sha256  = "f32b440516c63a2e8eec008a400509f1c4951d3ac95594de4a9acde7ef25aa39"
    }
    coraza = {
      module  = "github.com/jcchavezs/coraza-http-wasm-traefik"
      version = "v0.3.0"
      sha256  = "b96680b46e61287faae243e360db5de34e4f315e2a8ee105fedddc176e79b1e7"
    }
  }

  # Traefik version. Chart 41.6.0 ships v3.7.13, and no chart carries
  # v3.7.23, so the image tag is set in the chart values below. The newer
  # chart lines (42.x, 43.x) change the chart itself and 43.x moves to 3.8.
  traefik_version = "v3.7.23"

  # The init container uses the Traefik image (it has wget, unzip and
  # sha256sum), so no extra image is pulled. It is the same image as the main
  # container, so it is already on the node.
  traefik_image = "docker.io/traefik:${local.traefik_version}"
}

resource "kubernetes_namespace_v1" "traefik" {
  metadata {
    name = "traefik"
  }
}

resource "helm_release" "traefik_certificate" {
  name  = "traefik-certificate"
  chart = "${path.module}/config-chart"

  namespace        = kubernetes_namespace_v1.traefik.metadata[0].name
  create_namespace = false

  wait    = true
  atomic  = true
  timeout = 600

  values = [
    yamlencode({
      domain     = var.domain
      issuerName = var.certificate_issuer
    })
  ]

  depends_on = [
    kubernetes_namespace_v1.traefik
  ]
}

resource "helm_release" "traefik" {
  name       = "traefik"
  repository = "https://traefik.github.io/charts"
  chart      = "traefik"
  version    = var.traefik_version

  namespace        = kubernetes_namespace_v1.traefik.metadata[0].name
  create_namespace = false

  wait    = true
  atomic  = true
  timeout = 600

  values = [
    yamlencode({
      image = {
        tag = local.traefik_version
      }

      deployment = {
        replicas = 2

        # The chart sets GOMEMLIMIT to this share of the memory limit (3.75Gi
        # of 5Gi). Near that the Go GC runs more often, so idle Coraza guests
        # dropped from the WASM pool are freed before the 5Gi limit is hit.
        goMemLimitPercentage = 0.75

        additionalVolumes = [
          {
            name     = "plugins-local"
            emptyDir = {}
          }
        ]

        initContainers = [
          {
            name            = "fetch-plugins"
            image           = local.traefik_image
            imagePullPolicy = "IfNotPresent"
            # fetch-plugins.sh downloads, verifies and unpacks each plugin; see
            # the script for how the cache works after a node reboot.
            command = ["sh", "-c", file("${path.module}/fetch-plugins.sh"), "fetch-plugins.sh"]
            args = flatten([
              for name, p in local.traefik_plugins : [name, p.module, p.version, p.sha256]
            ])

            volumeMounts = [
              {
                name      = "plugins-local"
                mountPath = "/plugins-local"
              }
            ]

            resources = {
              requests = {
                cpu    = "10m"
                memory = "32Mi"
              }
              limits = {
                memory = "128Mi"
              }
            }

            securityContext = {
              allowPrivilegeEscalation = false
              readOnlyRootFilesystem   = true
              capabilities = {
                drop = ["ALL"]
              }
            }
          }
        ]
      }

      ingressClass = {
        enabled        = true
        isDefaultClass = true
      }

      # Reserve CPU and memory so Traefik keeps getting CPU time on a busy node.
      # Normal peaks are up to 3Gi (each Coraza request in flight loads its
      # own copy of the rule set, and each config reload rebuilds the pool).
      # The limit makes a burst restart only Traefik instead of Talos killing
      # other pods on the node.
      #
      # 5Gi is temporary, only while Coraza runs in Traefik. Once AppSec
      # phase B removes Coraza, measure Traefik's memory and lower the limit
      # (target about 1Gi).
      resources = {
        requests = {
          cpu    = "100m"
          memory = "1Gi"
        }
        limits = {
          memory = "5Gi"
        }
      }

      # The defaults (2 s timeout, 3 failures) restart Traefik after a few
      # seconds of CPU starvation. Allow 5 s per check and 5 failures.
      livenessProbe = {
        timeoutSeconds   = 5
        failureThreshold = 5
      }

      readinessProbe = {
        timeoutSeconds   = 5
        failureThreshold = 3
      }

      # Traefik's access logs are consumed by the CrowdSec agents.
      accessLog = {
        enabled = true
        format  = "json"

        fields = {
          defaultMode = "keep"

          headers = {
            defaultMode = "drop"

            # CF-Connecting-IP and X-Forwarded-For show the visitor address
            # Cloudflare forwarded (Coraza logs only the Cloudflare edge).
            names = {
              User-Agent       = "keep"
              Content-Type     = "keep"
              CF-Connecting-IP = "keep"
              X-Forwarded-For  = "keep"
            }
          }
        }
      }

      # Load the CrowdSec bouncer and Coraza plugins from the plugins-local
      # volume (filled by the fetch-plugins init container), not from
      # plugins.traefik.io. If a plugin fails to load, Traefik exits instead
      # of running with every plugin route dropped (all 404).
      experimental = {
        abortOnPluginFailure = true

        localPlugins = {
          for name, p in local.traefik_plugins : name => {
            moduleName = p.module
            mountPath  = "/plugins-local/src/${p.module}"
            type       = "localPath"
            volumeName = "plugins-local"
            subPath    = name
          }
        }
      }

      # Mount the key from the Kubernetes Secret as a file.
      volumes = [
        {
          name       = "crowdsec-bouncer-key"
          mountPath  = "/etc/traefik/crowdsec"
          type       = "secret"
          secretName = kubernetes_secret_v1.crowdsec_bouncer_key.metadata[0].name
        }
      ]

      providers = {
        kubernetesCRD = {
          enabled                      = true
          allowCrossNamespace          = false
          safeNaming                   = true
          defaultTLSResourcesNamespace = "traefik"
        }

        kubernetesIngress = {
          enabled = true
        }

        kubernetesGateway = {
          enabled = false
        }
      }

      gatewayClass = {
        enabled = false
      }

      api = {
        dashboard = false
        insecure  = false
      }

      # Expose :9100 through a ClusterIP Service and let Prometheus scrape it
      # (Go heap, config reloads, request metrics). Router labels give the
      # per-router status codes AppSec phase A needs. The traefik namespace
      # has no NetworkPolicy and monitoring egress is open, so Prometheus can
      # reach the pods.
      metrics = {
        prometheus = {
          addRoutersLabels = true

          service = {
            enabled = true
          }

          serviceMonitor = {
            enabled  = true
            interval = "30s"

            additionalLabels = {
              release = "prometheus-operator"
            }
          }
        }
      }

      service = {
        enabled = true

        annotations = {
          "metallb.io/loadBalancerIPs" = var.ingress_ip
        }

        spec = {
          type                  = "LoadBalancer"
          externalTrafficPolicy = "Local"
        }
      }

      ports = {
        web = {
          port = 8000

          expose = {
            default = true
          }

          exposedPort = 80

          # Only trust forwarded headers from Cloudflare proxy addresses.
          forwardedHeaders = {
            trustedIPs = local.cloudflare_ip_ranges
          }

          http = {
            aliasHeadersStrategy = "delete"

            middlewares = [
              "traefik_cloudflare-only@kubernetescrd"
            ]

            redirections = {
              entryPoint = {
                to        = "websecure"
                scheme    = "https"
                permanent = true
              }
            }
          }
        }

        websecure = {
          port = 8443

          expose = {
            default = true
          }

          exposedPort = 443

          forwardedHeaders = {
            trustedIPs = local.cloudflare_ip_ranges
          }

          http = {
            aliasHeadersStrategy = "delete"

            # Apply Cloudflare filtering first, then CrowdSec decisions.
            # Coraza is not global: its plugin buffers every response in
            # Traefik's memory and breaks WebSocket upgrades. Each Ingress
            # attaches it per router, and media/streaming routes skip it.
            middlewares = [
              "traefik_cloudflare-only@kubernetescrd",
              "traefik_crowdsec-bouncer@kubernetescrd"
            ]

            tls = {
              enabled = true
            }
          }
        }
      }

      tlsStore = {
        default = {
          defaultCertificate = {
            secretName = "bramwesel-me-tls"
          }
        }
      }

      global = {
        sendAnonymousUsage = false
      }

      topologySpreadConstraints = [
        {
          maxSkew           = 1
          topologyKey       = "kubernetes.io/hostname"
          whenUnsatisfiable = "ScheduleAnyway"

          labelSelector = {
            matchLabels = {
              "app.kubernetes.io/name" = "traefik"
            }
          }
        }
      ]

      # Traefik CRDs are installed by this Helm chart.
      # These objects therefore belong in this release, not the
      # earlier certificate config-chart release.
      extraObjects = [
        {
          apiVersion = "traefik.io/v1alpha1"
          kind       = "Middleware"

          metadata = {
            name      = "cloudflare-only"
            namespace = "{{ .Release.Namespace }}"
          }

          spec = {
            ipAllowList = {
              sourceRange      = local.cloudflare_ip_ranges
              rejectStatusCode = 403
            }
          }
        },

        {
          apiVersion = "traefik.io/v1alpha1"
          kind       = "Middleware"

          metadata = {
            name      = "crowdsec-bouncer"
            namespace = "{{ .Release.Namespace }}"
          }

          spec = {
            plugin = {
              bouncer = {
                enabled             = true
                crowdsecMode        = "stream"
                crowdsecLapiScheme  = "http"
                crowdsecLapiHost    = "crowdsec-service.crowdsec.svc.cluster.local:8080"
                crowdsecLapiPath    = "/"
                crowdsecLapiKeyFile = "/etc/traefik/crowdsec/BOUNCER_KEY_traefik"

                # Stream mode fetches the decision list every 15 s, so a new ban
                # takes effect within 15 s. Allow 20 failed fetches (about 5
                # minutes) before blocking all traffic, so a LAPI restart doesn't
                # return 403 to everyone. During that time the last fetched
                # blocklist stays in force.
                updateIntervalSeconds = 15
                updateMaxFailure      = 20

                # Trust X-Forwarded-For only when the proxy is Cloudflare.
                forwardedHeadersTrustedIps = local.cloudflare_ip_ranges

                # AppSec phase A (detect only): every request on websecure is
                # also sent to the CrowdSec AppSec component. It answers
                # "allow" (no in-band rules), so this never blocks. If AppSec
                # is down (unreachable) or fails (500), the request passes.
                # Only the first 1 MiB of a body is sent; the plugin keeps
                # that part in memory and streams the rest to the app.
                crowdsecAppsecEnabled          = true
                crowdsecAppsecHost             = "crowdsec-appsec-service.crowdsec.svc.cluster.local:7422"
                crowdsecAppsecPath             = "/"
                crowdsecAppsecFailureBlock     = false
                crowdsecAppsecUnreachableBlock = false
                crowdsecAppsecBodyLimit        = 1048576

                # One HTTP client serves both AppSec and the LAPI decision
                # stream, so this timeout covers the initial pull of the full
                # blocklist (about 15.6k decisions) too. 10 s (the plugin
                # default, which the stream has always used) leaves headroom
                # for that pull. A hung AppSec would delay requests by up to
                # 10 s before they pass (crowdsecAppsecUnreachableBlock false).
                httpTimeoutSeconds = 10
              }
            }
          }
        },

        {
          apiVersion = "traefik.io/v1alpha1"
          kind       = "Middleware"

          metadata = {
            name      = "coraza-waf-plugin"
            namespace = "{{ .Release.Namespace }}"
          }

          spec = {
            plugin = {
              coraza = {
                directives = [
                  "SecRuleEngine ${var.coraza_engine_mode}",
                  "SecDebugLog /dev/stdout",
                  "SecDebugLogLevel 3",
                  "Include @crs-setup.conf.example",

                  # Allow Immich's required DELETE API endpoints.
                  "SecRule REQUEST_HEADERS:Host \"@streq immich.bramwesel.me\" \"id:1001001,phase:1,pass,nolog,chain\"",
                  "SecRule REQUEST_METHOD \"@streq DELETE\" \"t:none,chain\"",
                  "SecRule REQUEST_FILENAME \"@rx ^/api/(sessions|sync/ack)$\" \"t:none,ctl:ruleRemoveById=911100\"",

                  # Allow Navidrome to delete missing library entries.
                  "SecRule REQUEST_HEADERS:Host \"@streq navidrome.bramwesel.me\" \"id:1001002,phase:1,pass,nolog,chain\"",
                  "SecRule REQUEST_METHOD \"@streq DELETE\" \"t:none,chain\"",
                  "SecRule REQUEST_FILENAME \"@streq /api/missing\" \"t:none,ctl:ruleRemoveById=911100\"",

                  # Allow Downtify's PUT/PATCH/DELETE API calls (password, username,
                  # preferences, playlists, deleting songs). CRS rule 911100 only
                  # allows GET, HEAD, POST and OPTIONS.
                  "SecRule REQUEST_HEADERS:Host \"@streq downtify.bramwesel.me\" \"id:1001003,phase:1,pass,nolog,chain\"",
                  "SecRule REQUEST_METHOD \"@rx ^(?:PUT|PATCH|DELETE)$\" \"t:none,chain\"",
                  "SecRule REQUEST_FILENAME \"@beginsWith /api/\" \"t:none,ctl:ruleRemoveById=911100\"",

                  "Include @owasp_crs/**.conf"
                ]
              }
            }
          }
        },

        # Every request in flight through Coraza gets its own copy of the rule
        # set, so cap how many requests per app reach it at once. Traefik
        # builds a separate counter for each router, so the cap is per app.
        # Requests over the cap get 429 without reaching Coraza. requestHost is
        # used because the client IP is always a Cloudflare edge.
        {
          apiVersion = "traefik.io/v1alpha1"
          kind       = "Middleware"

          metadata = {
            name      = "coraza-inflight"
            namespace = "{{ .Release.Namespace }}"
          }

          spec = {
            inFlightReq = {
              amount = 5
              sourceCriterion = {
                requestHost = true
              }
            }
          }
        },

        # For apps that send several requests at once in normal use:
        # Navidrome clients (peak 7).
        {
          apiVersion = "traefik.io/v1alpha1"
          kind       = "Middleware"

          metadata = {
            name      = "coraza-inflight-busy"
            namespace = "{{ .Release.Namespace }}"
          }

          spec = {
            inFlightReq = {
              amount = 8
              sourceCriterion = {
                requestHost = true
              }
            }
          }
        },

        # For Grafana only: a dashboard sends one query per panel plus its own
        # API calls at once (the Minecraft dashboard has 12 panels). From far
        # away each request stays in flight longer, so 8 was too few: 429s
        # from Spain on 2026-12-20.
        {
          apiVersion = "traefik.io/v1alpha1"
          kind       = "Middleware"

          metadata = {
            name      = "coraza-inflight-grafana"
            namespace = "{{ .Release.Namespace }}"
          }

          spec = {
            inFlightReq = {
              amount = 24
              sourceCriterion = {
                requestHost = true
              }
            }
          }
        },

        # For Downtify only: a library page load has up to 10 API calls in
        # flight through Coraza (measured 2026-12-09); 12 leaves room for one
        # reload while the previous page's requests are still being handled.
        {
          apiVersion = "traefik.io/v1alpha1"
          kind       = "Middleware"

          metadata = {
            name      = "coraza-inflight-downtify"
            namespace = "{{ .Release.Namespace }}"
          }

          spec = {
            inFlightReq = {
              amount = 12
              sourceCriterion = {
                requestHost = true
              }
            }
          }
        },

        # For Immich only: a page load or quick reload has up to 8 API calls in
        # flight through Coraza (measured 2026-12-16), plus some headroom. Its
        # static files and images skip Coraza (immich-static, immich-media).
        {
          apiVersion = "traefik.io/v1alpha1"
          kind       = "Middleware"

          metadata = {
            name      = "coraza-inflight-immich"
            namespace = "{{ .Release.Namespace }}"
          }

          spec = {
            inFlightReq = {
              amount = 10
              sourceCriterion = {
                requestHost = true
              }
            }
          }
        },

        # The middlewares the Ingress annotations reference: the in-flight cap
        # first, then Coraza.
        {
          apiVersion = "traefik.io/v1alpha1"
          kind       = "Middleware"

          metadata = {
            name      = "coraza-waf-global"
            namespace = "{{ .Release.Namespace }}"
          }

          spec = {
            chain = {
              middlewares = [
                { name = "coraza-inflight" },
                { name = "coraza-waf-plugin" }
              ]
            }
          }
        },

        {
          apiVersion = "traefik.io/v1alpha1"
          kind       = "Middleware"

          metadata = {
            name      = "coraza-waf-busy"
            namespace = "{{ .Release.Namespace }}"
          }

          spec = {
            chain = {
              middlewares = [
                { name = "coraza-inflight-busy" },
                { name = "coraza-waf-plugin" }
              ]
            }
          }
        },

        {
          apiVersion = "traefik.io/v1alpha1"
          kind       = "Middleware"

          metadata = {
            name      = "coraza-waf-grafana"
            namespace = "{{ .Release.Namespace }}"
          }

          spec = {
            chain = {
              middlewares = [
                { name = "coraza-inflight-grafana" },
                { name = "coraza-waf-plugin" }
              ]
            }
          }
        },

        {
          apiVersion = "traefik.io/v1alpha1"
          kind       = "Middleware"

          metadata = {
            name      = "coraza-waf-downtify"
            namespace = "{{ .Release.Namespace }}"
          }

          spec = {
            chain = {
              middlewares = [
                { name = "coraza-inflight-downtify" },
                { name = "coraza-waf-plugin" }
              ]
            }
          }
        },

        {
          apiVersion = "traefik.io/v1alpha1"
          kind       = "Middleware"

          metadata = {
            name      = "coraza-waf-immich"
            namespace = "{{ .Release.Namespace }}"
          }

          spec = {
            chain = {
              middlewares = [
                { name = "coraza-inflight-immich" },
                { name = "coraza-waf-plugin" }
              ]
            }
          }
        }
      ]
    })
  ]

  depends_on = [
    helm_release.traefik_certificate,
    kubernetes_secret_v1.crowdsec_bouncer_key,
    kubernetes_namespace_v1.traefik
  ]
}

resource "kubernetes_secret_v1" "crowdsec_bouncer_key" {
  metadata {
    name      = "crowdsec-bouncer-key"
    namespace = kubernetes_namespace_v1.traefik.metadata[0].name
  }

  type = "Opaque"

  data_wo = {
    "BOUNCER_KEY_traefik" = var.crowdsec_bouncer_key
  }

  data_wo_revision = parseint(substr(sha256(var.crowdsec_bouncer_key), 0, 8), 16)
}