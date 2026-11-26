# The host module's outputs; `aws-host` returns the same ones.

output "public_ip" {
  description = "The static public address."
  value       = google_compute_address.this.address
}

output "private_ip" {
  description = "The address inside the network."
  value       = google_compute_instance.this.network_interface[0].network_ip
}

output "ssh_user" {
  description = "The account Ansible connects with."
  value       = var.ssh_user
}

output "data_device" {
  description = "The data disk's stable device path on the VM."
  value       = "/dev/disk/by-id/google-${local.data_device_name}"
}

output "db_endpoint" {
  description = "Managed database endpoint (null: Postgres runs on the VM)."
  value       = null
}

output "bucket" {
  description = "Object storage bucket (null: files stay on the data disk)."
  value       = null
}
