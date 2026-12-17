# Baseline network policies for one application namespace.
#
# Policies created (all names start with "baseline-"):
#   baseline-default-deny            deny all ingress and egress
#   baseline-allow-dns               every pod may query kube-dns
#   baseline-allow-same-namespace    optional egress to pods in this namespace
#   baseline-ingress-<name>          one policy per entry in var.ingress
#   baseline-public-<name>           one policy per entry in var.public_ingress
#   baseline-egress-<name>           one policy per entry in var.cluster_egress
#   baseline-internet-<name>         one policy per entry in var.internet_egress
#
# Kubernetes network policies are additive: the default deny blocks everything
# and every other policy opens one explicitly named flow.
#
# Not needed:
#   * NFS volumes are mounted by the kubelet on the node, not by the pod.
#   * Kubelet health probes come from the node, which Cilium always allows.

locals {
  # Never reachable through internet egress rules.
  private_ranges = [
    "10.0.0.0/8",
    "172.16.0.0/12",
    "192.168.0.0/16",
    "169.254.0.0/16",
    "100.64.0.0/10",
  ]

  # Empty label maps are sent as null, which selects every pod (in the
  # namespace for pod_selector, in the source namespace for from/to).
  ingress_rules  = { for rule in var.ingress : rule.name => rule }
  public_rules   = { for rule in var.public_ingress : rule.name => rule }
  cluster_rules  = { for rule in var.cluster_egress : rule.name => rule }
  internet_rules = { for rule in var.internet_egress : rule.name => rule }
}

resource "kubernetes_network_policy_v1" "default_deny" {
  metadata {
    name      = "baseline-default-deny"
    namespace = var.namespace
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress", "Egress"]
  }
}

resource "kubernetes_network_policy_v1" "allow_dns" {
  metadata {
    name      = "baseline-allow-dns"
    namespace = var.namespace
  }

  spec {
    pod_selector {}
    policy_types = ["Egress"]

    egress {
      to {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "kube-system"
          }
        }

        pod_selector {
          match_labels = {
            "k8s-app" = "kube-dns"
          }
        }
      }

      ports {
        port     = "53"
        protocol = "UDP"
      }

      ports {
        port     = "53"
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "same_namespace_egress" {
  count = var.allow_same_namespace_egress ? 1 : 0

  metadata {
    name      = "baseline-allow-same-namespace"
    namespace = var.namespace
  }

  spec {
    pod_selector {}
    policy_types = ["Egress"]

    egress {
      to {
        pod_selector {}
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "ingress" {
  for_each = local.ingress_rules

  metadata {
    name      = "baseline-ingress-${each.key}"
    namespace = var.namespace
  }

  spec {
    pod_selector {
      match_labels = length(each.value.pod_labels) > 0 ? each.value.pod_labels : null
    }

    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = each.value.from_namespace
          }
        }

        pod_selector {
          match_labels = length(each.value.from_pod_labels) > 0 ? each.value.from_pod_labels : null
        }
      }

      ports {
        port     = tostring(each.value.port)
        protocol = "TCP"
      }
    }
  }
}

# Cilium matches an ip_block only against addresses outside the cluster, so
# this does not open the port to other pods.
resource "kubernetes_network_policy_v1" "public_ingress" {
  for_each = local.public_rules

  metadata {
    name      = "baseline-public-${each.key}"
    namespace = var.namespace
  }

  spec {
    pod_selector {
      match_labels = length(each.value.pod_labels) > 0 ? each.value.pod_labels : null
    }

    policy_types = ["Ingress"]

    ingress {
      from {
        ip_block {
          cidr = "0.0.0.0/0"
        }
      }

      ports {
        port     = tostring(each.value.port)
        protocol = each.value.protocol
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "cluster_egress" {
  for_each = local.cluster_rules

  metadata {
    name      = "baseline-egress-${each.key}"
    namespace = var.namespace
  }

  spec {
    pod_selector {
      match_labels = length(each.value.pod_labels) > 0 ? each.value.pod_labels : null
    }

    policy_types = ["Egress"]

    egress {
      to {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = each.value.to_namespace
          }
        }

        pod_selector {
          match_labels = length(each.value.to_pod_labels) > 0 ? each.value.to_pod_labels : null
        }
      }

      ports {
        port     = tostring(each.value.port)
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "internet_egress" {
  for_each = local.internet_rules

  metadata {
    name      = "baseline-internet-${each.key}"
    namespace = var.namespace
  }

  spec {
    pod_selector {
      match_labels = length(each.value.pod_labels) > 0 ? each.value.pod_labels : null
    }

    policy_types = ["Egress"]

    egress {
      to {
        ip_block {
          cidr   = "0.0.0.0/0"
          except = local.private_ranges
        }
      }

      dynamic "ports" {
        for_each = each.value.ports

        content {
          port     = tostring(ports.value)
          protocol = "TCP"
        }
      }
    }
  }
}