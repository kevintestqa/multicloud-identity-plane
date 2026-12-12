# Resource group and a short-lived onboarding identity for azcmagent.
# Only Owner / User Access Administrator can create the role assignment, not Contributor.

resource "azurerm_resource_group" "pawserenity_rg" {
  name     = var.resource_group_name
  location = var.azure_location
}

resource "azuread_application" "pawserenity_onboarding_app" {
  display_name = "pawserenity_onboarding_app"
}

resource "azuread_service_principal" "pawserenity_onboarding_sp" {
  client_id = azuread_application.pawserenity_onboarding_app.client_id
}

# The secret ends up in GCP instance metadata, readable by project viewers.
# Keep it short-lived; to rebuild the VM later, replace time_offset.pawserenity_onboarding_secret_expiry first.
resource "time_offset" "pawserenity_onboarding_secret_expiry" {
  offset_hours = var.onboarding_secret_hours
}

resource "azuread_application_password" "pawserenity_onboarding_secret" {
  application_id = azuread_application.pawserenity_onboarding_app.id
  display_name   = "azcmagent connect"
  end_date       = time_offset.pawserenity_onboarding_secret_expiry.rfc3339
}

# Least privilege: can only create/update Arc machines in this resource group.
resource "azurerm_role_assignment" "pawserenity_onboarding_role" {
  scope                = azurerm_resource_group.pawserenity_rg.id
  role_definition_name = "Azure Connected Machine Onboarding"
  principal_id         = azuread_service_principal.pawserenity_onboarding_sp.object_id
}

#
# Stage 2 — the Arc machine only exists after the agent has connected.
#

data "azurerm_arc_machine" "pawserenity_arc_machine" {
  count = var.enable_arc_config ? 1 : 0

  name                = var.vm_name
  resource_group_name = azurerm_resource_group.pawserenity_rg.name
}

# Entra join. mdmId "" = no Intune enrolment.
resource "azurerm_arc_machine_extension" "pawserenity_aad_login_extension" {
  count = var.enable_arc_config ? 1 : 0

  name           = "AADLoginForWindows"
  arc_machine_id = data.azurerm_arc_machine.pawserenity_arc_machine[0].id
  location       = var.azure_location
  publisher      = "Microsoft.Azure.ActiveDirectory"
  type           = "AADLoginForWindows"
  settings       = jsonencode({ mdmId = "" })
}

# Access comes from the group, never a direct user assignment.
resource "azurerm_role_assignment" "pawserenity_login_role" {
  count = var.enable_arc_config && var.grant_group_login ? 1 : 0

  scope                = data.azurerm_arc_machine.pawserenity_arc_machine[0].id
  role_definition_name = "Virtual Machine User Login"
  principal_id         = azuread_group.pawserenity_arc_login_group.object_id
}
