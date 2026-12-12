output "vpc_id" {
  value = aws_vpc.pawserenity.id
}

output "subnet_ids" {
  value = { for k, s in aws_subnet.private : k => s.id }
}

output "directory_id" {
  value = aws_directory_service_directory.pawserenity.id
}

output "directory_dns_ips" {
  value = aws_directory_service_directory.pawserenity.dns_ip_addresses
}

output "core_instance_id" {
  value = aws_instance.core.id
}

output "control_instance_id" {
  value = aws_instance.control.id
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
  value = aws_ssoadmin_permission_set.operator.arn
}

output "entra_group_ids" {
  value = { for k, g in azuread_group.access : k => g.object_id }
}
