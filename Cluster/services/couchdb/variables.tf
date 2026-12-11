variable "namespace" {
  description = "Namespace for CouchDB."
  type        = string
  default     = "couchdb"
}

variable "couchdb_version" {
  description = "Official couchdb image tag. Pin an exact release, never a moving tag like \"3\" or \"latest\"."
  type        = string
  default     = "3.5.3"

  validation {
    condition     = can(regex("^3\\.[0-9]+\\.[0-9]+(\\.[0-9]+)?$", var.couchdb_version))
    error_message = "couchdb_version must be an exact 3.x release such as 3.5.3 (the image also uses four-part tags such as 3.5.2.1)."
  }
}

variable "tailscale_hostname" {
  description = "Short hostname assigned to the Tailscale ingress."
  type        = string
  default     = "couchdb"
}

variable "tailnet_domain" {
  description = "Tailnet DNS suffix, for example tail1e7df1.ts.net. Together with tailscale_hostname it forms the server URL for LiveSync."
  type        = string
}

variable "storage_class_name" {
  description = "StorageClass for the CouchDB data volume. CouchDB needs a block device (iSCSI), not NFS."
  type        = string
  default     = "truenas-iscsi"
}

variable "storage_size" {
  description = "Size of the CouchDB data volume. Can be increased later."
  type        = string
  default     = "10Gi"
}

variable "database" {
  description = "Database that LiveSync syncs the vault to. The sync user is its only member."
  type        = string
  default     = "obsidian"

  validation {
    condition     = can(regex("^[a-z][a-z0-9_-]*$", var.database))
    error_message = "The database name must start with a lowercase letter and contain only lowercase letters, digits, _ and -."
  }
}

variable "cors_origins" {
  description = "Origins allowed by CORS: the Obsidian desktop app, the mobile app and localhost, as documented by LiveSync."
  type        = list(string)
  default     = ["app://obsidian.md", "capacitor://localhost", "http://localhost"]
}

variable "avoid_nodes" {
  description = "Node hostnames CouchDB and its init Job must not run on."
  type        = list(string)
  default     = []
}

variable "admin_username" {
  description = "CouchDB server admin user, for Fauxton and the init Job. Never used by Obsidian."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[a-z][a-z0-9_-]*$", var.admin_username))
    error_message = "The admin username must start with a lowercase letter and contain only lowercase letters, digits, _ and -."
  }
}

variable "admin_password" {
  description = "CouchDB server admin password."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9]{32,}$", var.admin_password))
    error_message = "The admin password must contain at least 32 alphanumeric characters."
  }
}

variable "couchdb_secret" {
  description = "Secret that signs CouchDB session cookies ([chttpd_auth] secret)."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9]{32,}$", var.couchdb_secret))
    error_message = "The CouchDB secret must contain at least 32 alphanumeric characters."
  }
}

variable "sync_username" {
  description = "Non-admin user that Obsidian logs in with. It can only read and write the database in var.database."
  type        = string
  default     = "obsidian"

  validation {
    condition     = can(regex("^[a-z][a-z0-9_-]*$", var.sync_username))
    error_message = "The sync username must start with a lowercase letter and contain only lowercase letters, digits, _ and -."
  }
}

variable "sync_password" {
  description = "Password of the sync user. Ends up in the LiveSync settings and the setup URI on each device."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9]{24,}$", var.sync_password))
    error_message = "The sync password must contain at least 24 alphanumeric characters."
  }
}
