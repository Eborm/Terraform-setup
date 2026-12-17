
resource "helm_release" "alloy" {
  name       = "alloy"
  namespace  = var.namespace
  repository = "https://grafana.github.io/helm-charts"
  chart      = "alloy"
  version    = var.chart_version

  atomic  = true
  timeout = 600
  wait    = true

  values = [
    yamlencode({
      fullnameOverride = "alloy"

      alloy = {
        configMap = {
          create  = true
          content = file("${path.module}/config.alloy")
        }

        enableReporting = false
        storagePath     = "/tmp/alloy"

        # Readiness probe timeout (chart default 1s).
        timeoutSeconds = 5
      }

      controller = {
        type     = "deployment"
        replicas = 1
      }

      serviceMonitor = {
        enabled = true

        # Must match serviceMonitorSelector on the Prometheus CR.
        additionalLabels = {
          release = "prometheus-operator"
        }
      }

      rbac = {
        create = true

        rules = [
          {
            apiGroups = [""]
            resources = [
              "pods",
              "pods/log",
              "namespaces"
            ]
            verbs = [
              "get",
              "list",
              "watch"
            ]
          }
        ]
      }
    })
  ]
}
