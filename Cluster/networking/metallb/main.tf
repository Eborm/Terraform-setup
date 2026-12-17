resource "kubernetes_namespace_v1" "metallb" {
  metadata {
    name = "metallb-system"

    labels = {
      "pod-security.kubernetes.io/enforce" = "privileged"
      "pod-security.kubernetes.io/audit"   = "privileged"
      "pod-security.kubernetes.io/warn"    = "privileged"
    }
  }
}

resource "helm_release" "metallb" {
  name       = "metallb"
  repository = "https://metallb.github.io/metallb"
  chart      = "metallb"
  version    = var.metallb_version

  namespace = kubernetes_namespace_v1.metallb.metadata[0].name

  create_namespace = false

  wait    = true
  atomic  = true
  timeout = 600

  values = [
    yamlencode({
      # We are using native Layer 2 mode.
      frrk8s = {
        enabled = false
      }

      # Probe timeouts: 5s instead of the chart's 1s.
      controller = {
        livenessProbe = {
          timeoutSeconds = 5
        }

        readinessProbe = {
          timeoutSeconds = 5
        }
      }

      speaker = {
        livenessProbe = {
          timeoutSeconds = 5
        }

        readinessProbe = {
          timeoutSeconds = 5
        }

        frr = {
          enabled = false
        }
      }
    })
  ]

  depends_on = [
    kubernetes_namespace_v1.metallb
  ]
}

resource "helm_release" "metallb_config" {
  name = "metallb-config"

  chart = "${path.module}/config-chart"

  namespace = kubernetes_namespace_v1.metallb.metadata[0].name

  values = [
    yamlencode({
      ingressIP  = var.ingress_ip
      serviceIPs = var.service_ips
    })
  ]

  wait    = true
  atomic  = true
  timeout = 600

  depends_on = [
    helm_release.metallb
  ]
}