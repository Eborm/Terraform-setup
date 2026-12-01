variable "hostname" {
  description = "External hostname used for Navidrome."
  type        = string
}

variable "uid" {
  description = "UID used by the Navidrome container."
  type        = number
  default     = 3002
}

variable "gid" {
  description = "GID used by the Navidrome container."
  type        = number
  default     = 3003
}

variable "navidrome_data_path" {
  description = "Path to the Navidrome data directory."
  type        = string
  default     = "/mnt/Media/navidrome"
}

variable "navidrome_music_path" {
  description = "Path to the Navidrome music directory."
  type        = string
  default     = "/mnt/Media/music"
}

variable "storage_server_ip" {
  description = "IP address of the storage server."
  type        = string
  default     = "127.0.0.1"
}