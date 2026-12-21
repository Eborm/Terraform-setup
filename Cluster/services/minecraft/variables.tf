variable "namespace" {
  description = "Namespace for the Minecraft server."
  type        = string
  default     = "minecraft"
}

variable "image_tag" {
  description = "itzg/minecraft-server release with the Java version, for example 2026.12.0-java25. Never a moving tag such as java25 or latest."
  type        = string
  default     = "2026.12.0-java25"

  validation {
    condition     = can(regex("^[0-9]{4}\\.[0-9]+\\.[0-9]+-java[0-9]+$", var.image_tag))
    error_message = "image_tag must be an exact release such as 2026.12.0-java25."
  }
}

variable "image_digest" {
  description = "Digest that belongs to image_tag."
  type        = string
  default     = "sha256:a24eddcd8030a3d1debf24ab0a569203838481abf77bcf8225c9ee4254b066b1"
}

variable "minecraft_version" {
  description = "Minecraft version. Every plugin in main.tf must support it."
  type        = string
  default     = "26.3"
}

variable "paper_build" {
  description = "Paper build of minecraft_version, from the STABLE channel."
  type        = number
  default     = 277
}

variable "level_name" {
  description = "World folder. A name that does not exist yet creates a new world; the old one stays on the volume."
  type        = string
}

variable "motd" {
  description = "Text in the server list."
  type        = string
}

variable "max_players" {
  description = "Maximum number of players."
  type        = number
  default     = 50
}

variable "ops" {
  description = "Java player names that are operators."
  type        = list(string)
  default     = []
}

variable "allow_end" {
  description = "Whether players can enter the End. Changing it restarts the server."
  type        = bool
  default     = true
}

variable "ops_only" {
  description = "true turns the whitelist on with only the operators on it, to test before opening the server. Players who were added to the whitelist in the game can join too."
  type        = bool
  default     = false
}

variable "banned_players" {
  description = "Players to add to the ban list once."
  type = list(object({
    uuid   = string
    name   = string
    reason = optional(string, "Banned on the old server")
  }))
  default   = []
  sensitive = true
}

variable "banned_ips" {
  description = "IP addresses to add to the IP ban list once."
  type = list(object({
    ip     = string
    reason = optional(string, "Banned on the old server")
  }))
  default   = []
  sensitive = true
}

variable "rcon_password" {
  description = "RCON password. RCON gives full control of the server."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9]{24,}$", var.rcon_password))
    error_message = "rcon_password must be at least 24 letters and digits."
  }
}

variable "rcon_port" {
  description = "RCON port, only reachable inside the cluster."
  type        = number
}

variable "grim_discord_webhook_url" {
  description = "Discord webhook for GrimAC alerts. null turns the webhook off."
  type        = string
  sensitive   = true
  default     = null

  validation {
    condition     = var.grim_discord_webhook_url == null || can(regex("^https://(canary\\.)?discord\\.com/api(/v[0-9]+)?/webhooks/[0-9]+/[A-Za-z0-9_-]+(\\?thread_id=[0-9]+)?$", var.grim_discord_webhook_url))
    error_message = "grim_discord_webhook_url must look like https://discord.com/api/webhooks/<id>/<token>, with nothing before or after it except an optional ?thread_id=<id>."
  }
}

variable "public_hostname" {
  description = "Public DNS name that resolves to the home address. Geyser gives it to Bedrock players."
  type        = string
}

variable "load_balancer_ip" {
  description = "MetalLB address for the game ports. The router forwards to it."
  type        = string
}

variable "nodes" {
  description = "Nodes the server may run on."
  type        = list(string)
  default     = ["talos-odh-c30", "talos-vwp-9t2"]

  validation {
    condition     = length(var.nodes) > 0
    error_message = "nodes must name at least one node."
  }
}

variable "heap_size" {
  description = "Java heap. The memory limit must leave room above it."
  type        = string
  default     = "4G"
}

variable "cpu_request" {
  description = "CPU request."
  type        = string
  default     = "1500m"
}

variable "memory_request" {
  description = "Memory request. The server really uses this much, because the heap is claimed at the start."
  type        = string
  default     = "6Gi"
}

variable "memory_limit" {
  description = "Memory limit."
  type        = string
  default     = "7Gi"
}

variable "storage_class_name" {
  description = "StorageClass for the data volume. The world needs a block device (iSCSI), not NFS."
  type        = string
  default     = "truenas-iscsi"
}

variable "storage_size" {
  description = "Size of the data volume. Can be increased later."
  type        = string
  default     = "30Gi"
}
