variable "namespace" {
  description = "Namespace that receives the baseline network policies."
  type        = string
}

variable "ingress" {
  description = "Inbound allow rules. Each entry allows TCP on one container port to the pods matching pod_labels (empty = all pods), from pods in from_namespace (default traefik), optionally narrowed with from_pod_labels."
  type = list(object({
    name            = string
    port            = number
    pod_labels      = optional(map(string), {})
    from_namespace  = optional(string, "traefik")
    from_pod_labels = optional(map(string), {})
  }))
  default = []

  validation {
    condition     = length(var.ingress) == length(distinct([for rule in var.ingress : rule.name]))
    error_message = "Each ingress rule needs a unique name."
  }
}

variable "public_ingress" {
  description = "Container ports open to every address outside the cluster (internet and LAN), for services that do not go through Traefik."
  type = list(object({
    name       = string
    port       = number
    protocol   = optional(string, "TCP")
    pod_labels = optional(map(string), {})
  }))
  default = []

  validation {
    condition     = length(var.public_ingress) == length(distinct([for rule in var.public_ingress : rule.name]))
    error_message = "Each public_ingress rule needs a unique name."
  }
}

variable "cluster_egress" {
  description = "Outbound allow rules to pods in other namespaces, for example an app calling another app's internal Service. Same-namespace traffic is controlled by allow_same_namespace_egress."
  type = list(object({
    name          = string
    port          = number
    pod_labels    = optional(map(string), {})
    to_namespace  = string
    to_pod_labels = optional(map(string), {})
  }))
  default = []

  validation {
    condition     = length(var.cluster_egress) == length(distinct([for rule in var.cluster_egress : rule.name]))
    error_message = "Each cluster_egress rule needs a unique name."
  }
}

variable "internet_egress" {
  description = "Pods that may connect to the public internet (default port 443). Private, link-local and CGNAT ranges are always excluded, so the LAN, TrueNAS and the Kubernetes API stay unreachable."
  type = list(object({
    name       = string
    pod_labels = optional(map(string), {})
    ports      = optional(list(number), [443])
  }))
  default = []

  validation {
    condition     = length(var.internet_egress) == length(distinct([for rule in var.internet_egress : rule.name]))
    error_message = "Each internet_egress rule needs a unique name."
  }
}

variable "allow_same_namespace_egress" {
  description = "Let pods send traffic to other pods in the same namespace. The receiving pod still needs an ingress rule. Set to false for single-pod namespaces."
  type        = bool
  default     = true
}