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

resource "kubernetes_service_account_v1" "prometheus" {
  metadata {
    name      = "prometheus"
    namespace = var.namespace
  }
}

resource "kubernetes_cluster_role_v1" "prometheus" {
  metadata {
    name = "prometheus-server"
  }

  # Permission for Kubernetes service discovery and node metrics.
  rule {
    api_groups = [""]
    resources = [
      "nodes",
      "nodes/metrics",
      "services",
      "endpoints",
      "pods",
      "namespaces"
    ]
    verbs = ["get", "list", "watch"]
  }

  rule {
    api_groups = [""]
    resources  = ["configmaps"]
    verbs      = ["get"]
  }

  rule {
    api_groups = ["networking.k8s.io"]
    resources  = ["ingresses"]
    verbs      = ["get", "list", "watch"]
  }

  rule {
    non_resource_urls = ["/metrics"]
    verbs             = ["get"]
  }
}

resource "kubernetes_cluster_role_binding_v1" "prometheus" {
  metadata {
    name = "prometheus-server"
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role_v1.prometheus.metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.prometheus.metadata[0].name
    namespace = var.namespace
  }
}

# Internal access only. Grafana will use this Service later.
resource "kubernetes_service_v1" "prometheus" {
  metadata {
    name      = "prometheus"
    namespace = var.namespace

    labels = {
      "app.kubernetes.io/name" = "prometheus"
    }
  }

  spec {
    type = "ClusterIP"

    selector = {
      prometheus = "prometheus"
    }

    port {
      name        = "web"
      port        = 9090
      target_port = 9090
      protocol    = "TCP"
    }
  }
}

resource "helm_release" "prometheus" {
  name      = "prometheus"
  chart     = "${path.module}/config-chart"
  namespace = var.namespace

  create_namespace = false

  wait    = true
  atomic  = true
  timeout = 600

  values = [
    yamlencode({
      prometheus = {
        serviceAccountName      = kubernetes_service_account_v1.prometheus.metadata[0].name
        alertmanagerServiceName = "alertmanager-main"
        retention               = var.retention
        retentionSize           = var.retention_size
        securityContext         = local.security_context

        storage = {
          storageClassName = var.storage_class_name
          size             = var.storage_size
        }
      }
    })
  ]

  depends_on = [
    kubernetes_cluster_role_binding_v1.prometheus,
    kubernetes_service_v1.prometheus
  ]
}

# cAdvisor metrics from every kubelet, for per-container CPU, memory, disk
# and network usage. The Operator keeps the kube-system kubelet Service
# (prometheus-operator-kube-p-kubelet) in sync with the node list.
#
# Prometheus has a 2Gi memory limit and a 15GB size cap, so only a fixed list
# of metrics is kept:
#   * CPU, memory, disk and OOM metrics only for real containers; series
#     without a container label are pod and cgroup aggregates.
#   * cAdvisor reports network metrics only per pod, never per container.
#     Keep the pod's eth0; drop host-level series and the host interfaces that
#     hostNetwork pods report.
resource "kubernetes_manifest" "cadvisor_service_monitor" {
  manifest = {
    apiVersion = "monitoring.coreos.com/v1"
    kind       = "ServiceMonitor"

    metadata = {
      name      = "kubelet-cadvisor"
      namespace = var.namespace

      labels = {
        # Must match serviceMonitorSelector on the Prometheus CR.
        release = "prometheus-operator"
      }
    }

    spec = {
      jobLabel = "k8s-app"

      namespaceSelector = {
        matchNames = ["kube-system"]
      }

      selector = {
        matchLabels = {
          "k8s-app" = "kubelet"
        }
      }

      endpoints = [
        {
          port     = "https-metrics"
          path     = "/metrics/cadvisor"
          scheme   = "https"
          interval = "30s"

          # Keep cAdvisor's namespace, pod and container labels instead of
          # the kubelet Service's own.
          honorLabels = true

          # The Prometheus ServiceAccount has get on nodes/metrics.
          bearerTokenFile = "/var/run/secrets/kubernetes.io/serviceaccount/token"

          # Each Talos kubelet serves a certificate from its own self-signed
          # CA, which Prometheus cannot verify.
          tlsConfig = {
            insecureSkipVerify = true
          }

          relabelings = [
            {
              sourceLabels = ["__meta_kubernetes_endpoint_address_target_name"]
              targetLabel  = "node"
            },
          ]

          metricRelabelings = [
            {
              sourceLabels = ["__name__"]
              regex        = "container_(cpu_usage_seconds_total|memory_working_set_bytes|memory_rss|fs_reads_bytes_total|fs_writes_bytes_total|network_receive_bytes_total|network_transmit_bytes_total|oom_events_total)"
              action       = "keep"
            },
            {
              sourceLabels = ["__name__", "container"]
              regex        = "container_(cpu|memory|fs|oom)_.+;.+"
              targetLabel  = "__tmp_keep"
              replacement  = "true"
            },
            {
              sourceLabels = ["__name__", "pod", "interface"]
              regex        = "container_network_.+;.+;eth0"
              targetLabel  = "__tmp_keep"
              replacement  = "true"
            },
            {
              sourceLabels = ["__tmp_keep"]
              regex        = "true"
              action       = "keep"
            },
          ]
        },
      ]
    }
  }

  depends_on = [helm_release.prometheus]
}