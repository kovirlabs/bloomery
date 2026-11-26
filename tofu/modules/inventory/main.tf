# The hand-off: writes the Ansible inventory of one environment from the
# host module's outputs. Ansible reads it and knows nothing about the cloud.
#
# Variables go on the host, not under `all: vars:`, so they take precedence
# over the defaults in ansible/group_vars/all.yml.

terraform {
  required_version = ">= 1.8.0"
  required_providers {
    local = {
      source  = "hashicorp/local"
      version = ">= 2.5"
    }
  }
}

variable "env" {
  description = "Environment name; the file is ansible/inventories/generated/<env>.yml."
  type        = string
}

variable "host" {
  description = "The host module's outputs."
  type = object({
    public_ip   = string
    private_ip  = string
    ssh_user    = string
    data_device = string
    db_endpoint = optional(string)
    bucket      = optional(string)
  })
}

variable "sites" {
  description = "The sites of the host, keyed by name (ansible/group_vars/all.yml has every setting). A site without domains gets <name>.<public_ip>.sslip.io."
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
  validation {
    condition     = alltrue([for name in keys(var.sites) : can(regex("^[a-z][a-z0-9-]{1,30}$", name))])
    error_message = "Site names are 2-31 lower-case letters, digits and hyphens, starting with a letter."
  }
}

variable "acme_email" {
  description = "Email for the ACME account; empty uses Caddy's own certificate."
  type        = string
  default     = ""
}

variable "ssh_allowed_cidrs" {
  description = "Who may reach SSH at the host firewall."
  type        = list(string)
  default     = ["0.0.0.0/0", "::/0"]
}

variable "extra_vars" {
  description = "More Ansible variables for the host (admin_users, restic_repository...)."
  type        = any
  default     = {}
}

variable "inventory_dir" {
  description = "Where to write the file."
  type        = string
}

locals {
  # Unset settings are left out, so the defaults in group_vars apply.
  sites = {
    for name, site in var.sites : name => merge(
      { for k, v in site : k => v if v != null },
      { domains = coalesce(site.domains, ["${name}.${var.host.public_ip}.sslip.io"]) },
    )
  }

  host_vars = merge(
    {
      ansible_host      = var.host.public_ip
      ansible_user      = var.host.ssh_user
      private_ip        = var.host.private_ip
      runtime           = "container"
      tls_mode          = var.acme_email != "" ? var.acme_email : "internal"
      data_device       = var.host.data_device
      ssh_allowed_cidrs = var.ssh_allowed_cidrs
      sites             = local.sites
    },
    var.host.db_endpoint == null ? {} : { db_endpoint = var.host.db_endpoint },
    var.host.bucket == null ? {} : { bucket = var.host.bucket },
    var.extra_vars,
  )
}

resource "local_file" "inventory" {
  filename        = "${var.inventory_dir}/${var.env}.yml"
  file_permission = "0644"
  content = join("", [
    "# Written by OpenTofu (tofu/modules/inventory). Do not edit: change\n",
    "# tofu/envs/${var.env} and apply.\n",
    yamlencode({ all = { hosts = { (var.env) = local.host_vars } } }),
  ])
}

output "path" {
  description = "The inventory file."
  value       = local_file.inventory.filename
}

output "sites" {
  description = "The sites as written, with their domains."
  value       = local.sites
}
