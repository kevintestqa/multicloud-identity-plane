output "vpc_id" {
  value = aws_vpc.pawserenity_vpc.id
}

output "subnet_ids" {
  value = { for k, s in aws_subnet.pawserenity_private_subnet : k => s.id }
}

output "directory_id" {
  value = aws_directory_service_directory.pawserenity_directory.id
}

output "directory_dns_ips" {
  value = aws_directory_service_directory.pawserenity_directory.dns_ip_addresses
}

output "core_instance_id" {
  value = aws_instance.pawserenity_core_instance.id
}

output "control_instance_id" {
  value = aws_instance.pawserenity_control_instance.id
}

output "sso_instance_arn" {
  value = local.sso_instance_arn
}

output "identity_store_id" {
  value = local.identity_store_id
}

output "access_portal_url" {
  value = "https://${local.identity_store_id}.awsapps.com/start"
}

output "permission_set_arn" {
  value = aws_ssoadmin_permission_set.pawserenity_operator_permset.arn
}

output "entra_group_ids" {
  value = { for k, g in azuread_group.pawserenity_access_groups : k => g.object_id }
}
