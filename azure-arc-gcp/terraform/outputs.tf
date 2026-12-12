output "vm_public_ip" {
  description = "Ephemeral; changes on every stop/start."
  value       = google_compute_instance.pawserenity_vm.network_interface[0].access_config[0].nat_ip
}

output "hosts_entry" {
  description = "Add to /etc/hosts for pawserenity-vm-entra.rdp."
  value       = "${google_compute_instance.pawserenity_vm.network_interface[0].access_config[0].nat_ip}  ${var.vm_name}"
}

output "reset_password_command" {
  description = "Run in your own terminal; the password is shown once and never stored."
  value       = "gcloud compute reset-windows-password ${var.vm_name} --zone ${var.gcp_zone} --project ${var.gcp_project} --user local-admin"
}

output "onboarding_log" {
  value = "On the VM: C:\\ProgramData\\pawserenity-arc-onboard.log"
}

output "arc_machine_id" {
  value = var.enable_arc_config ? data.azurerm_arc_machine.pawserenity_arc_machine[0].id : "stage 2 not enabled"
}
