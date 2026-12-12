# AWS Managed Microsoft AD (the bank's "legacy" domain).
# This is NOT the IAM Identity Center identity source; workforce identity comes from Entra (D5).
# Creation takes ~20–40 minutes.

resource "aws_directory_service_directory" "pawserenity_directory" {
  name        = var.directory_name
  short_name  = var.directory_short_name
  password    = var.directory_admin_password
  type        = "MicrosoftAD"
  description = "Pawserenity Bank Managed AD"
  edition     = "Standard"

  vpc_settings {
    vpc_id     = aws_vpc.pawserenity_vpc.id
    subnet_ids = [for s in aws_subnet.pawserenity_private_subnet : s.id]
  }

  lifecycle {
    # The password can't be read back; ignoring it stops an imported directory being replaced.
    ignore_changes = [password]
  }
}

# The directory creates its own "<id>_controllers" security group; tag it as Pawserenity.
resource "aws_ec2_tag" "pawserenity_directory_sg_tag" {
  for_each = local.pawserenity_tags

  resource_id = aws_directory_service_directory.pawserenity_directory.security_group_id
  key         = each.key
  value       = each.value
}
