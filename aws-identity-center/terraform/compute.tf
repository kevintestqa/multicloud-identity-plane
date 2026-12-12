# PAWBANK-CORE01 machine identity + domain join.

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "pawserenity_core_role" {
  name               = "pawserenity_core_role"
  description        = "PAWBANK-CORE01 AWS identity: SSM management and Directory Service seamless join"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "pawserenity_core_role_policy" {
  for_each = toset([
    "AmazonSSMManagedInstanceCore",
    "AmazonSSMDirectoryServiceAccess",
  ])

  role       = aws_iam_role.pawserenity_core_role.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/${each.key}"
}

resource "aws_iam_instance_profile" "pawserenity_core_instance_profile" {
  name = aws_iam_role.pawserenity_core_role.name
  role = aws_iam_role.pawserenity_core_role.name
}

data "aws_ssm_parameter" "windows_2025" {
  name = "/aws/service/ami-windows-latest/Windows_Server-2025-English-Full-Base"
}

resource "aws_instance" "pawserenity_core_instance" {
  ami                    = data.aws_ssm_parameter.windows_2025.value
  instance_type          = var.core_instance_type
  subnet_id              = aws_subnet.pawserenity_private_subnet["a"].id
  vpc_security_group_ids = [aws_security_group.pawserenity_core_sg.id]
  iam_instance_profile   = aws_iam_instance_profile.pawserenity_core_instance_profile.name

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    volume_size = 30
    volume_type = "gp3"
    tags        = local.pawserenity_tags
  }

  tags = { Name = var.core_instance_name }

  # Endpoints must exist before the SSM agent starts, or it won't register.
  depends_on = [aws_vpc_endpoint.pawserenity_vpc_endpoint]

  lifecycle {
    # A newer AMI must not replace a domain-joined server.
    ignore_changes = [ami]
  }
}

# Seamless domain join through SSM (DNS IPs are looked up via the ds endpoint).
resource "aws_ssm_association" "pawserenity_domain_join" {
  name = "AWS-JoinDirectoryServiceDomain"

  targets {
    key    = "InstanceIds"
    values = [aws_instance.pawserenity_core_instance.id]
  }

  parameters = {
    directoryId   = aws_directory_service_directory.pawserenity_directory.id
    directoryName = aws_directory_service_directory.pawserenity_directory.name
  }
}

# Negative-test control resource in the DEFAULT VPC, explicitly NOT Pawserenity (D12).

data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default_a" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
  filter {
    name   = "availability-zone"
    values = ["${var.aws_region}a"]
  }
}

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

locals {
  control_tags = {
    Name        = var.control_instance_name
    Project     = "OtherProject"
    Environment = var.tag_environment
    Application = "ControlResource"
  }
}

resource "aws_instance" "pawserenity_control_instance" {
  ami                         = data.aws_ssm_parameter.al2023.value
  instance_type               = "t3.micro"
  subnet_id                   = sort(data.aws_subnets.default_a.ids)[0]
  associate_public_ip_address = false

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    tags = local.control_tags
  }

  # Overrides the provider default_tags (Project=PawserenityBank) key by key.
  tags = local.control_tags

  lifecycle {
    ignore_changes = [ami]
  }
}

# A stopped instance is enough for the deny test.
resource "aws_ec2_instance_state" "pawserenity_control_instance_state" {
  instance_id = aws_instance.pawserenity_control_instance.id
  state       = "stopped"
}
