# Entra groups, membership and enterprise-app assignments.
# Entra is the source of truth (D7); never edit these groups in AWS.
# The enterprise app itself (gallery app, SAML, SCIM token) is created manually (see README).

data "azuread_service_principal" "aws_app" {
  object_id = var.aws_app_service_principal_object_id
}

resource "azuread_group" "access" {
  for_each = var.entra_groups

  display_name     = each.key
  security_enabled = true
  mail_enabled     = false
}

# Direct membership only — Entra does not provision nested group members to AWS.
resource "azuread_group_member" "operators" {
  for_each = toset(var.operator_member_object_ids)

  group_object_id  = azuread_group.access["AWS_Pawserenity_Operators"].object_id
  member_object_id = each.value
}

# Group assignment via Graph works without an Entra ID P1 licence (D15).
# Assigned groups are what puts users in SCIM scope ("assigned users and groups only").
resource "azuread_app_role_assignment" "groups" {
  for_each = azuread_group.access

  app_role_id         = var.aws_app_role_id
  principal_object_id = each.value.object_id
  resource_object_id  = data.azuread_service_principal.aws_app.object_id
}
