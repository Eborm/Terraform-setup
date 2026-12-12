variable "namespace" {
  description = "Existing namespace for Prometheus"
  type        = string
}

variable "retention" {
  description = "How long Prometheus retains metrics"
  type        = string
  default     = "7d"
}

variable "retention_size" {
  description = "Maximum TSDB size (blocks and WAL) before Prometheus deletes the oldest blocks. Keep it well below storage_size: compaction needs free space."
  type        = string
  default     = "15GB"
}

variable "storage_class_name" {
  description = "StorageClass for the TSDB volume. Prometheus needs a block device (iSCSI), not NFS."
  type        = string
  default     = "truenas-iscsi"
}

variable "storage_size" {
  description = "Size of the TSDB volume. Can be increased later."
  type        = string
  default     = "20Gi"
}