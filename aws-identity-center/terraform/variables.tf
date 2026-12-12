#
# AWS
#
variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "tag_project" {
  description = "Authorization tag. The Operator policy is scoped to this value."
  type        = string
  default     = "PawserenityBank"
}

variable "tag_environment" {
  type    = string
  default = "Production"
}

variable "tag_application" {
  type    = string
  default = "PawserenityCoreBanking"
}

variable "vpc_cidr" {
  type    = string
  default = "10.30.0.0/16"
}

variable "private_subnets" {
  description = "Two private subnets in different AZs (Managed AD requires two). Avoid us-east-1e (use1-az3)."
  type = map(object({
    cidr = string
    az   = string
  }))
  default = {
    a = { cidr = "10.30.10.0/24", az = "us-east-1a" }
    b = { cidr = "10.30.20.0/24", az = "us-east-1b" }
  }
}

variable "directory_name" {
  type    = string
  default = "corp.pawserenitybank.com"
}

variable "directory_short_name" {
  type    = string
  default = "PAWBANK"
}

variable "directory_admin_password" {
  description = "Managed AD 'Admin' password. Supply via TF_VAR_directory_admin_password; never commit it. Note: it is stored in Terraform state."
  type        = string
  sensitive   = true
}

variable "core_instance_name" {
  type    = string
  default = "PAWBANK-CORE01"
}

variable "core_instance_type" {
  type    = string
  default = "t3.medium"
}

variable "control_instance_name" {
  type    = string
  default = "NOT-PAWSERENITY-TEST01"
}

#
# IAM Identity Center
#
variable "permission_set_name" {
  type    = string
  default = "pawserenity_operator_permset"
}

variable "permission_set_session_duration" {
  type    = string
  default = "PT1H"
}

variable "enable_account_assignment" {
  description = <<-EOT
    Stage 2 switch. The pawserenity_operators_group group only exists in the IAM Identity Center
    identity store after SCIM has provisioned it from Entra, so the account assignment
    must be created in a second apply (see scripts/pawserenity.py bootstrap).
  EOT
  type        = bool
  default     = false
}

#
# Microsoft Entra ID
#
variable "entra_tenant_id" {
  type = string
}

variable "aws_app_service_principal_object_id" {
  description = "Object ID of the 'AWS IAM Identity Center' enterprise app service principal (created manually from the Entra gallery)."
  type        = string
}

variable "aws_app_role_id" {
  description = "ID of the gallery app's 'User' app role (az ad sp show --id <sp-object-id> --query \"appRoles[?value=='User'].id\")."
  type        = string
}

variable "entra_groups" {
  description = <<-EOT
    Access groups:
      ReadOnly  - inspect Pawserenity resources, no operational rights (no permission set yet)
      Operators - approved operational actions (pawserenity_operator_permset permission set)
      Admins    - future scoped Pawserenity admin, NOT AdministratorAccess (no permission set yet)
  EOT
  type        = set(string)
  default     = ["pawserenity_readonly_group", "pawserenity_operators_group", "pawserenity_admins_group"]
}

variable "operator_member_object_ids" {
  description = "Entra user object IDs that are DIRECT members of pawserenity_operators_group (nested groups are not provisioned). Empty list = revoked."
  type        = list(string)
  default     = []
}
