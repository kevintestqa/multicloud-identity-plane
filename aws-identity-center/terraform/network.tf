# Dedicated private VPC. No IGW, no NAT (decisions D1–D3).

resource "aws_vpc" "pawserenity" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "pawserenity-vpc" }
}

resource "aws_subnet" "private" {
  for_each = var.private_subnets

  vpc_id            = aws_vpc.pawserenity.id
  cidr_block        = each.value.cidr
  availability_zone = each.value.az

  tags = { Name = "pawserenity-private-${each.key}" }
}

# Local route only — nothing leaves the VPC except through interface endpoints.
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.pawserenity.id
  tags   = { Name = "pawserenity-private-rt" }
}

resource "aws_route_table_association" "private" {
  for_each = aws_subnet.private

  subnet_id      = each.value.id
  route_table_id = aws_route_table.private.id
}

resource "aws_security_group" "endpoints" {
  name        = "pawserenity-endpoints-sg"
  description = "HTTPS from Pawserenity VPC to SSM and DS interface endpoints"
  vpc_id      = aws_vpc.pawserenity.id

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

  tags = { Name = "pawserenity-endpoints-sg" }
}

# PAWBANK-CORE01: no inbound at all. Access is SSM / Fleet Manager only.
resource "aws_security_group" "core" {
  name        = "pawserenity-core-sg"
  description = "PAWBANK-CORE01 - no inbound; managed via Systems Manager"
  vpc_id      = aws_vpc.pawserenity.id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "pawserenity-core-sg" }
}

# ssm/ssmmessages/ec2messages = Session Manager + Fleet Manager RDP.
# ds = lets the SSM domain-join document call Directory Service privately.
resource "aws_vpc_endpoint" "interface" {
  for_each = toset(["ssm", "ssmmessages", "ec2messages", "ds"])

  vpc_id              = aws_vpc.pawserenity.id
  service_name        = "com.amazonaws.${var.aws_region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = [aws_subnet.private["a"].id]
  security_group_ids  = [aws_security_group.endpoints.id]

  tags = { Name = "pawserenity-${each.key}-endpoint" }
}
