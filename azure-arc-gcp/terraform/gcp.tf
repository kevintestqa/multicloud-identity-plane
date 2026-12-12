# Windows Server 2025 VM in GCP.
# The local admin password is NOT managed here: run `gcloud compute reset-windows-password` yourself.

data "google_compute_default_service_account" "default" {}

resource "google_compute_firewall" "pawserenity_firewall_rdp" {
  name        = "pawserenity-firewall-rdp"
  description = "RDP from a single /32 to rdp-allowed tagged VMs"
  network     = "default"
  direction   = "INGRESS"
  priority    = 1000

  allow {
    protocol = "tcp"
    ports    = ["3389"]
  }

  source_ranges = [var.rdp_source_cidr]
  target_tags   = ["rdp-allowed"]
}

resource "google_compute_instance" "pawserenity_vm" {
  name         = var.vm_name
  machine_type = var.machine_type
  zone         = var.gcp_zone
  tags         = ["rdp-allowed"]

  boot_disk {
    initialize_params {
      image = "windows-cloud/windows-2025"
      size  = 50
      type  = "pd-balanced"
    }
  }

  network_interface {
    network = "default"
    # Ephemeral public IP, (changes on every start).
    access_config {}
  }

  shielded_instance_config {
    enable_secure_boot          = false
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  service_account {
    email = data.google_compute_default_service_account.default.email
    scopes = [
      "https://www.googleapis.com/auth/devstorage.read_only",
      "https://www.googleapis.com/auth/logging.write",
      "https://www.googleapis.com/auth/monitoring.write",
      "https://www.googleapis.com/auth/pubsub",
      "https://www.googleapis.com/auth/service.management.readonly",
      "https://www.googleapis.com/auth/servicecontrol",
      "https://www.googleapis.com/auth/trace.append",
    ]
  }

  # Installs the Connected Machine agent and runs `azcmagent connect` on first boot.
  # Idempotent: exits early on later boots once the agent reports Connected.
  metadata = {
    windows-startup-script-ps1 = templatefile("${path.module}/templates/arc-onboard.ps1.tftpl", {
      sp_app_id       = azuread_application.pawserenity_onboarding_app.client_id
      sp_secret       = replace(azuread_application_password.pawserenity_onboarding_secret.value, "'", "''")
      tenant_id       = var.entra_tenant_id
      subscription_id = var.azure_subscription_id
      resource_group  = azurerm_resource_group.pawserenity_rg.name
      location        = var.azure_location
      resource_name   = var.vm_name
    })
  }

  depends_on = [azurerm_role_assignment.pawserenity_onboarding_role]
}
