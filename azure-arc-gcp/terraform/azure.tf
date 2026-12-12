# Resource group and a short-lived onboarding identity for azcmagent.
# Only Owner / User Access Administrator can create the role assignment, not Contributor.

resource "azurerm_resource_group" "arc" {
  name     = var.resource_group_name
  location = var.azure_location
}

resource "azuread_application" "onboarding" {
  display_name = "pawserenity-arc-onboarding"
}

resource "azuread_service_principal" "onboarding" {
  client_id = azuread_application.onboarding.client_id
}

# The secret ends up in GCP instance metadata, readable by project viewers.
# Keep it short-lived; to rebuild the VM later, replace time_offset.onboarding_secret first.
resource "time_offset" "onboarding_secret" {
  offset_hours = var.onboarding_secret_hours
}

resource "azuread_application_password" "onboarding" {
  application_id = azuread_application.onboarding.id
  display_name   = "azcmagent connect"
  end_date       = time_offset.onboarding_secret.rfc3339
}

# Least privilege: can only create/update Arc machines in this resource group.
resource "azurerm_role_assignment" "onboarding" {
  scope                = azurerm_resource_group.arc.id
  role_definition_name = "Azure Connected Machine Onboarding"
  principal_id         = azuread_service_principal.onboarding.object_id
}

#
# Stage 2 — the Arc machine only exists after the agent has connected.
#

data "azurerm_arc_machine" "vm" {
  count = var.enable_arc_config ? 1 : 0

  name                = var.vm_name
  resource_group_name = azurerm_resource_group.arc.name
}

# Entra join. mdmId "" = no Intune enrolment.
resource "azurerm_arc_machine_extension" "aad_login" {
  count = var.enable_arc_config ? 1 : 0

  name           = "AADLoginForWindows"
  arc_machine_id = data.azurerm_arc_machine.vm[0].id
  location       = var.azure_location
  publisher      = "Microsoft.Azure.ActiveDirectory"
  type           = "AADLoginForWindows"
  settings       = jsonencode({ mdmId = "" })
}

# Access comes from the group, never a direct user assignment.
resource "azurerm_role_assignment" "group_login" {
  count = var.enable_arc_config && var.grant_group_login ? 1 : 0

  scope                = data.azurerm_arc_machine.vm[0].id
  role_definition_name = "Virtual Machine User Login"
  principal_id         = azuread_group.arc_login.object_id
}
