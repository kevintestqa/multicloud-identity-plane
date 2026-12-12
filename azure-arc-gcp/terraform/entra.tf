# Entra users are created and passworded by hand; Terraform only manages the
# login group and its membership.

data "azuread_user" "members" {
  for_each = toset(var.arc_login_member_upns)

  user_principal_name = each.value
}

resource "azuread_group" "pawserenity_arc_login_group" {
  display_name     = var.arc_login_group_name
  description      = "Users authorized for standard login to Pawserenity Azure Arc servers"
  security_enabled = true
  mail_enabled     = false
}

resource "azuread_group_member" "pawserenity_arc_login_member" {
  for_each = data.azuread_user.members

  group_object_id  = azuread_group.pawserenity_arc_login_group.object_id
  member_object_id = each.value.object_id
}
