# One VM that runs the stack of every site: its own network, a firewall, a static
# address and a data disk that outlives the VM.

locals {
  zone = var.zone != "" ? var.zone : "${var.region}-b"
  tag  = var.name
  # The data disk appears on the VM as /dev/disk/by-id/google-<device_name>.
  # Kept from before the rename: a new device name replaces the attachment.
  data_device_name = "wrought-data"
  data_disk        = var.protect_data ? google_compute_disk.data_protected[0] : google_compute_disk.data[0]
}

check "extras_not_implemented" {
  assert {
    condition     = !var.use_managed_db && !var.use_object_storage
    error_message = "use_managed_db and use_object_storage need the gcp-extras module, which is not implemented yet."
  }
}

# The latest Debian stable image, looked up by family, never hard-coded.
data "google_compute_image" "debian" {
  family  = "debian-13"
  project = "debian-cloud"
}

resource "google_compute_network" "this" {
  name                    = var.name
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "this" {
  name          = var.name
  region        = var.region
  network       = google_compute_network.this.id
  ip_cidr_range = "10.10.0.0/24"
}

resource "google_compute_firewall" "web" {
  name        = "${var.name}-web"
  network     = google_compute_network.this.id
  description = "HTTP and HTTPS (and HTTP/3) from anywhere"
  direction   = "INGRESS"
  target_tags = [local.tag]

  source_ranges = ["0.0.0.0/0"]

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }
  allow {
    protocol = "udp"
    ports    = ["443"]
  }
}

resource "google_compute_firewall" "ssh" {
  count = length(var.allowed_admin_cidrs) > 0 ? 1 : 0

  name        = "${var.name}-ssh"
  network     = google_compute_network.this.id
  description = "SSH from the admin addresses only"
  direction   = "INGRESS"
  target_tags = [local.tag]

  source_ranges = var.allowed_admin_cidrs

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_compute_firewall" "iap_ssh" {
  count = var.enable_iap_ssh ? 1 : 0

  name        = "${var.name}-iap-ssh"
  network     = google_compute_network.this.id
  description = "SSH through Identity-Aware Proxy"
  direction   = "INGRESS"
  target_tags = [local.tag]

  # Google's IAP TCP forwarding range.
  source_ranges = ["35.235.240.0/20"]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_compute_address" "this" {
  name   = var.name
  region = var.region
}

# The data disk, twice: `prevent_destroy` cannot depend on a variable, so
# the protected and the disposable disk are separate resources and
# `protect_data` picks which one exists.
resource "google_compute_disk" "data_protected" {
  count = var.protect_data ? 1 : 0

  name = "${var.name}-data"
  zone = local.zone
  type = "pd-balanced"
  size = var.disk_gb

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_compute_disk" "data" {
  count = var.protect_data ? 0 : 1

  name = "${var.name}-data"
  zone = local.zone
  type = "pd-balanced"
  size = var.disk_gb
}

# A service account with no roles: the VM can write its own logs and
# metrics and nothing else in the project.
resource "google_service_account" "this" {
  account_id   = var.name
  display_name = "Hammerwright host ${var.name}"
}

resource "google_compute_instance" "this" {
  name         = var.name
  zone         = local.zone
  machine_type = var.machine_size
  tags         = [local.tag]

  # Lets the machine type change with a stop and start instead of a rebuild.
  allow_stopping_for_update = true

  boot_disk {
    initialize_params {
      image = data.google_compute_image.debian.self_link
      size  = var.boot_disk_gb
      type  = "pd-balanced"
    }
  }

  attached_disk {
    source      = local.data_disk.id
    device_name = local.data_device_name
  }

  network_interface {
    subnetwork = google_compute_subnetwork.this.id
    access_config {
      nat_ip = google_compute_address.this.address
    }
  }

  metadata = {
    ssh-keys               = join("\n", [for key in var.ssh_keys : "${var.ssh_user}:${trimspace(key)}"])
    block-project-ssh-keys = "true"
  }

  service_account {
    email  = google_service_account.this.email
    scopes = ["logging-write", "monitoring-write"]
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  lifecycle {
    # A newer Debian image must not rebuild a running server; OS updates
    # come from unattended-upgrades.
    ignore_changes = [boot_disk[0].initialize_params[0].image]
  }
}
