# Dedicated private VPC. No IGW, no NAT (decisions D1–D3).

resource "aws_vpc" "pawserenity_vpc" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "pawserenity_vpc" }
}

resource "aws_subnet" "pawserenity_private_subnet" {
  for_each = var.private_subnets

  vpc_id            = aws_vpc.pawserenity_vpc.id
  cidr_block        = each.value.cidr
  availability_zone = each.value.az

  tags = { Name = "pawserenity_private_subnet_${each.key}" }
}

# Local route only — nothing leaves the VPC except through interface endpoints.
resource "aws_route_table" "pawserenity_private_rt" {
  vpc_id = aws_vpc.pawserenity_vpc.id
  tags   = { Name = "pawserenity_private_rt" }
}

resource "aws_route_table_association" "pawserenity_private_rt_assoc" {
  for_each = aws_subnet.pawserenity_private_subnet

  subnet_id      = each.value.id
  route_table_id = aws_route_table.pawserenity_private_rt.id
}

resource "aws_security_group" "pawserenity_endpoints_sg" {
  name        = "pawserenity_endpoints_sg"
  description = "HTTPS from Pawserenity VPC to SSM and DS interface endpoints"
  vpc_id      = aws_vpc.pawserenity_vpc.id

  ingress {
    description = "Pawserenity VPC"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "pawserenity_endpoints_sg" }
}

# PAWBANK-CORE01: no inbound at all. Access is SSM / Fleet Manager only.
resource "aws_security_group" "pawserenity_core_sg" {
  name        = "pawserenity_core_sg"
  description = "PAWBANK-CORE01 - no inbound; managed via Systems Manager"
  vpc_id      = aws_vpc.pawserenity_vpc.id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "pawserenity_core_sg" }
}

# ssm/ssmmessages/ec2messages = Session Manager + Fleet Manager RDP.
# ds = lets the SSM domain-join document call Directory Service privately.
resource "aws_vpc_endpoint" "pawserenity_vpc_endpoint" {
  for_each = toset(["ssm", "ssmmessages", "ec2messages", "ds"])

  vpc_id              = aws_vpc.pawserenity_vpc.id
  service_name        = "com.amazonaws.${var.aws_region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = [aws_subnet.pawserenity_private_subnet["a"].id]
  security_group_ids  = [aws_security_group.pawserenity_endpoints_sg.id]

  tags = { Name = "pawserenity_${each.key}_endpoint" }
}
