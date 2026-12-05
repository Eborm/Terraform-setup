
variable "storage_server_ip" {
  description = "IP address of the TrueNAS NFS server."
  type        = string
}

variable "music_path" {
  description = "TrueNAS path containing the music library."
  type        = string
}

variable "data_path" {
  description = "Existing Downtify data directory on TrueNAS."
  type        = string
}

variable "hostname" {
  description = "Hostname used to access Downtify."
  type        = string
}
