variable "metallb_version" {
  type    = string
  default = "0.16.1"
}

variable "ingress_ip" {
  type    = string
  default = "192.168.68.190"
}

variable "service_ips" {
  description = "Addresses for LoadBalancer Services other than Traefik: pool name => IP. Each must be free on the LAN and outside the DHCP range."
  type        = map(string)
  default     = {}
}
