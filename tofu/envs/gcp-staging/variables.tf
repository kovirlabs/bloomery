variable "project" {
  description = "The Google Cloud project ID."
  type        = string
}

variable "region" {
  description = "Region for everything in this environment."
  type        = string
  default     = "us-central1"
}

variable "machine_size" {
  description = "Machine type."
  type        = string
  default     = "e2-small"
}

variable "disk_gb" {
  description = "Data disk size in GB."
  type        = number
  default     = 20
}

variable "ssh_keys" {
  description = "Public SSH keys that may log in (the contents of ~/.ssh/id_ed25519.pub)."
  type        = list(string)
}

variable "allowed_admin_cidrs" {
  description = "Addresses that may reach SSH, e.g. [\"203.0.113.7/32\"]."
  type        = list(string)
}

variable "sites" {
  description = "The sites of the server, keyed by name; `src` is the site folder, absolute or relative to the repository. Without `domains` a site gets <name>.<public-ip>.sslip.io (no DNS needed). Other settings: ansible/group_vars/all.yml."
  type = map(object({
    src       = string
    domains   = optional(list(string))
    tls       = optional(string)
    output    = optional(string)
    image     = optional(string)
    memory_mb = optional(number)
    cpus      = optional(number)
    mode      = optional(string)
    state     = optional(string)
    backups   = optional(bool)
  }))
  default = {
    main = { src = "site" }
  }
}

variable "acme_email" {
  description = "Email for the Let's Encrypt account. Empty: Caddy's own (untrusted) certificate."
  type        = string
  default     = ""
}

variable "protect_data" {
  description = "Refuse to destroy the data disk."
  type        = bool
  default     = false
}

variable "state_passphrase" {
  description = "Passphrase that encrypts the state (set TF_VAR_state_passphrase; 16+ characters)."
  type        = string
  sensitive   = true
}
