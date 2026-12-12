#
# GCP
#
variable "gcp_project" {
  type = string
}

variable "gcp_region" {
  type    = string
  default = "us-central1"
}

variable "gcp_zone" {
  type    = string
  default = "us-central1-a"
}

variable "vm_name" {
  description = "Used for the GCP VM, the Windows hostname and the Arc resource name."
  type        = string
  default     = "pawserenity-gcp-01"
}

variable "machine_type" {
  type    = string
  default = "e2-standard-2"
}

variable "rdp_source_cidr" {
  description = "Your current public IP as /32. Update when your home IP changes."
  type        = string

  validation {
    condition     = endswith(var.rdp_source_cidr, "/32")
    error_message = "Restrict RDP to a single address (/32)."
  }
}

#
# Azure / Entra
#
variable "azure_subscription_id" {
  type = string
}

variable "entra_tenant_id" {
  type = string
}

variable "resource_group_name" {
  type    = string
  default = "rg-pawserenity-arc"
}

variable "azure_location" {
  type    = string
  default = "eastus"
}

variable "onboarding_secret_hours" {
  description = "Lifetime of the onboarding service principal secret. It is passed to the VM in GCP metadata, so keep it short."
  type        = number
  default     = 24
}

variable "arc_login_group_name" {
  type    = string
  default = "Pawserenity_Arc_Users"
}

variable "arc_login_member_upns" {
  description = "Users who get Entra RDP via group membership. Direct members only."
  type        = list(string)
  default     = []
}

#
# Stages
#
variable "enable_arc_config" {
  description = "Stage 2: set true once the VM shows as Connected in Azure Arc."
  type        = bool
  default     = false
}

variable "grant_group_login" {
  description = "Whether the group holds Virtual Machine User Login on the Arc machine."
  type        = bool
  default     = true
}
