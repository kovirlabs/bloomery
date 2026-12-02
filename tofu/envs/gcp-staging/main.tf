# The `gcp-staging` environment on Google Cloud.
#
#   make init TARGET=gcp-staging      (once; see backend.hcl.example)
#   make deploy TARGET=gcp-staging    plan, apply, then Ansible

terraform {
  required_version = ">= 1.8.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.0, < 8.0"
    }
    local = {
      source  = "hashicorp/local"
      version = ">= 2.5"
    }
  }

  # State in a GCS bucket; the bucket's name comes from backend.hcl
  # (`tofu init -backend-config=backend.hcl`).
  # The prefix (where the state lives) and the environment name below keep
  # their names from before the rename: a new prefix finds no state, and a
  # new name replaces every resource, the data disk included
  # (docs/rename-2026-11.md).
  backend "gcs" {
    prefix = "bloomery/gcp-staging"
  }

  # Client-side state encryption: the state holds no secrets Ingotyard put
  # there, but providers record everything they know, so it is encrypted
  # before it leaves this machine. The passphrase comes from
  # TF_VAR_state_passphrase; lose it and the state cannot be read.
  encryption {
    key_provider "pbkdf2" "state" {
      passphrase = var.state_passphrase
    }
    method "aes_gcm" "state" {
      keys = key_provider.pbkdf2.state
    }
    state {
      method   = method.aes_gcm.state
      enforced = true
    }
    plan {
      method   = method.aes_gcm.state
      enforced = true
    }
  }
}

provider "google" {
  project = var.project
  region  = var.region
}

module "host" {
  source = "../../modules/gcp-host"

  # Kept from before the rename (see the backend above).
  name                = "wrought-staging"
  region              = var.region
  machine_size        = var.machine_size
  disk_gb             = var.disk_gb
  ssh_keys            = var.ssh_keys
  allowed_admin_cidrs = var.allowed_admin_cidrs
  protect_data        = var.protect_data
}

module "inventory" {
  source = "../../modules/inventory"

  env           = "gcp-staging"
  host          = module.host
  sites         = var.sites
  acme_email    = var.acme_email
  inventory_dir = abspath("${path.root}/../../../ansible/inventories/generated")
}

output "public_ip" {
  value = module.host.public_ip
}

output "urls" {
  description = "Each site's canonical address."
  value       = { for name, site in module.inventory.sites : name => "https://${site.domains[0]}/" }
}

output "ssh" {
  value = "ssh ${module.host.ssh_user}@${module.host.public_ip}"
}
