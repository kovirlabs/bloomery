# The host module's inputs. `aws-host` takes the same ones, so environments
# look alike on both clouds.

variable "name" {
  description = "Name of the environment; prefixes every resource (e.g. wrought-staging)."
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,40}$", var.name))
    error_message = "Use lower-case letters, digits and hyphens, starting with a letter."
  }
}

variable "region" {
  description = "Region, e.g. europe-west1."
  type        = string
}

variable "zone" {
  description = "Zone within the region. Empty: the region's `-b` zone."
  type        = string
  default     = ""
}

variable "machine_size" {
  description = "Machine type. e2-medium is 2 vCPU (shared) and 4 GB."
  type        = string
  default     = "e2-medium"
}

variable "disk_gb" {
  description = "Size of the data disk (database, published HTML, media, backups)."
  type        = number
  default     = 50
}

variable "boot_disk_gb" {
  description = "Size of the boot disk."
  type        = number
  default     = 20
}

variable "ssh_user" {
  # Kept from before the rename: existing hosts have this account, and the
  # generated inventory connects with it.
  description = "The account Ansible connects with; created from ssh_keys."
  type        = string
  default     = "bloomery"
}

variable "ssh_keys" {
  description = "Public SSH keys allowed to log in as ssh_user."
  type        = list(string)
  validation {
    condition     = length(var.ssh_keys) > 0
    error_message = "Give at least one public key, or Ansible cannot reach the host."
  }
}

variable "allowed_admin_cidrs" {
  description = "Who may reach SSH (port 22). Empty closes it; use IAP then (enable_iap_ssh)."
  type        = list(string)
  default     = []
}

variable "enable_iap_ssh" {
  description = "Also allow SSH through Identity-Aware Proxy (gcloud compute ssh --tunnel-through-iap)."
  type        = bool
  default     = false
}

variable "use_managed_db" {
  description = "Use Cloud SQL instead of Postgres on the VM (gcp-extras; not implemented yet)."
  type        = bool
  default     = false
}

variable "use_object_storage" {
  description = "Create a bucket for media and backups (gcp-extras; not implemented yet)."
  type        = bool
  default     = false
}

variable "protect_data" {
  description = "Refuse to destroy the data disk. Keep true for anything you care about; false lets a trial be torn down."
  type        = bool
  default     = true
}
