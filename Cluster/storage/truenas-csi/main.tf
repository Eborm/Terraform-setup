resource "kubernetes_namespace_v1" "truenas_csi" {
  metadata {
    name = "truenas-csi"

    labels = {
      "pod-security.kubernetes.io/enforce" = "privileged"
      "pod-security.kubernetes.io/audit"   = "privileged"
      "pod-security.kubernetes.io/warn"    = "privileged"
    }
  }
}

resource "kubernetes_secret_v1" "truenas_api" {
  metadata {
    name      = "truenas-api-credentials"
    namespace = kubernetes_namespace_v1.truenas_csi.metadata[0].name
  }

  type = "Opaque"

  data_wo = {
    "api-key" = var.truenas_api_key
  }

  data_wo_revision = parseint(substr(sha256(var.truenas_api_key), 0, 8), 16)
}

resource "helm_release" "truenas_csi" {
  name = "truenas-csi"

  repository = "https://raw.githubusercontent.com/truenas/truenas-csi/master/charts"
  chart      = "truenas-csi"
  version    = var.chart_version

  namespace = kubernetes_namespace_v1.truenas_csi.metadata[0].name

  create_namespace = false

  wait    = true
  atomic  = true
  timeout = 600

  postrender = {
    binary_path = var.postrender_runtime == "pwsh" ? "pwsh" : "bash"

    # The last two arguments are the log levels of csi-provisioner and
    # csi-attacher. Above 2 and 4 they log the CHAP secret.
    args = var.postrender_runtime == "pwsh" ? [
      "-NoLogo",
      "-NoProfile",
      "-NonInteractive",
      "-File",
      "${path.module}/postrender-truenas-csi.ps1",
      "2",
      "4"
      ] : [
      "${path.module}/postrender-truenas-csi.sh",
      "2",
      "4"
    ]
  }

  values = [
    yamlencode({
      truenas = {
        url = "wss://${var.truenas_host}/api/current"

        defaultPool = var.truenas_pool

        nfsServer = var.truenas_host

        insecureSkipTLS = var.insecure_skip_tls

        caBundle = var.truenas_ca_certificate

        existingSecret    = kubernetes_secret_v1.truenas_api.metadata[0].name
        existingSecretKey = "api-key"

        # iSCSI portal the nodes log in to.
        iscsiPortal = "${var.truenas_host}:3260"
      }

      storageClasses = [
        {
          name = "truenas-nfs"

          isDefault = false

          reclaimPolicy = "Retain"

          allowVolumeExpansion = true

          volumeBindingMode = "Immediate"

          mountOptions = [
            "nfsvers=4.1"
          ]

          parameters = {
            protocol = "nfs"

            pool = var.truenas_pool

            datasetPath = "k8s/nfs"

            compression = "LZ4"

            sync = "STANDARD"

            "nfs.rootSquash" = "true"
          }
        },
        {
          name = "truenas-nfs-loki"

          isDefault = false

          reclaimPolicy = "Retain"

          allowVolumeExpansion = true

          volumeBindingMode = "Immediate"

          mountOptions = [
            "nfsvers=4.1"
          ]

          parameters = {
            protocol = "nfs"

            pool = var.truenas_pool

            datasetPath = "k8s/nfs"

            compression = "LZ4"

            sync = "STANDARD"

            "nfs.rootSquash" = "false"
            "nfs.networks"   = "192.168.68.0/24"
          }
        },
        {
          name = "truenas-nfs-postgres"

          isDefault = false

          reclaimPolicy = "Retain"

          allowVolumeExpansion = true

          volumeBindingMode = "Immediate"

          mountOptions = [
            "nfsvers=4.1"
          ]

          parameters = {
            protocol = "nfs"

            pool = var.truenas_pool

            datasetPath = "k8s/nfs"

            compression = "LZ4"

            sync = "STANDARD"

            "nfs.rootSquash" = "false"
            "nfs.networks"   = "192.168.68.0/24"
          }
        },
        {
          # Block storage (ZVOL over iSCSI) for databases. Each volume is
          # attached by one node and formatted ext4, so PostgreSQL gets a
          # normal disk instead of an NFS share.
          name = "truenas-iscsi"

          isDefault = false

          reclaimPolicy = "Retain"

          allowVolumeExpansion = true

          volumeBindingMode = "Immediate"

          # Online discard: ext4 sends UNMAP when files are deleted, so freed
          # blocks return to the pool (sparse zvols only).
          mountOptions = [
            "discard"
          ]

          parameters = {
            protocol = "iscsi"

            pool = var.truenas_pool

            datasetPath = "k8s/iscsi"

            compression = "LZ4"

            sync = "STANDARD"

            volblocksize = "16K"

            # Thin-provision new zvols (no refreservation).
            sparse = "true"

            "iscsi.blocksize"  = "4096"
            "iscsi.chapUser"   = var.iscsi_chap_user
            "iscsi.chapSecret" = var.iscsi_chap_secret
          }
        }
      ]
    })
  ]

  depends_on = [
    kubernetes_namespace_v1.truenas_csi,
    kubernetes_secret_v1.truenas_api
  ]
}