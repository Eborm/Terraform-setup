
resource "kubernetes_namespace_v1" "tailscale" {
  metadata {
    name = "tailscale"

    # Tailscale proxy pods need NET_ADMIN, so this namespace is privileged.
    labels = {
      "pod-security.kubernetes.io/enforce" = "privileged"
      "pod-security.kubernetes.io/audit"   = "privileged"
      "pod-security.kubernetes.io/warn"    = "privileged"
    }
  }
}

resource "kubernetes_secret_v1" "operator_oauth" {
  metadata {
    name      = "operator-oauth"
    namespace = kubernetes_namespace_v1.tailscale.metadata[0].name
  }

  type = "Opaque"

  data_wo = {
    client_id     = var.oauth_client_id
    client_secret = var.oauth_client_secret
  }

  data_wo_revision = parseint(
    substr(
      sha256(join(":", [
        var.oauth_client_id,
        var.oauth_client_secret
      ])),
      0,
      8
    ),
    16
  )
}

resource "helm_release" "tailscale_operator" {
  name       = "tailscale-operator"
  repository = "https://pkgs.tailscale.com/helmcharts"
  chart      = "tailscale-operator"
  version    = var.chart_version

  namespace        = kubernetes_namespace_v1.tailscale.metadata[0].name
  create_namespace = false

  wait    = true
  atomic  = true
  timeout = 600

  values = [
    yamlencode({
      installCRDs = true

      operatorConfig = {
        defaultTags = [
          "tag:k8s-operator"
        ]
      }
    })
  ]

  depends_on = [
    kubernetes_secret_v1.operator_oauth
  ]
}
