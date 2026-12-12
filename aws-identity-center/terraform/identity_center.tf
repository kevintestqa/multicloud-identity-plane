# IAM Identity Center.
#
# Terraform cannot enable the organization instance, configure the external IdP (SAML)
# or turn on automatic provisioning (SCIM). Those stay manual (see README); this file
# reads the existing instance and builds the permission set on top of it.

data "aws_ssoadmin_instances" "this" {}

locals {
  sso_instance_arn  = tolist(data.aws_ssoadmin_instances.this.arns)[0]
  identity_store_id = tolist(data.aws_ssoadmin_instances.this.identity_store_ids)[0]
}

data "aws_iam_policy_document" "operator" {
  statement {
    sid = "AllowEC2Discovery"
    actions = [
      "ec2:DescribeInstances",
      "ec2:DescribeInstanceStatus",
      "ec2:DescribeTags",
      "ec2:DescribeVolumes",
      "ec2:DescribeSecurityGroups",
      "ec2:DescribeSubnets",
      "ec2:DescribeVpcs",
    ]
    resources = ["*"]
  }

  # No Terminate, no CreateTags/DeleteTags: otherwise an operator could re-tag
  # a resource into the boundary (D13).
  statement {
    sid = "OperatePawserenityBankInstances"
    actions = [
      "ec2:StartInstances",
      "ec2:StopInstances",
      "ec2:RebootInstances",
    ]
    resources = ["arn:${data.aws_partition.current.partition}:ec2:${var.aws_region}:${data.aws_caller_identity.current.account_id}:instance/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Project"
      values   = [var.tag_project]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Environment"
      values   = [var.tag_environment]
    }
  }
}

resource "aws_ssoadmin_permission_set" "pawserenity_operator_permset" {
  instance_arn     = local.sso_instance_arn
  name             = var.permission_set_name
  description      = "Operational access to tagged Pawserenity Bank resources"
  session_duration = var.permission_set_session_duration
}

resource "aws_ssoadmin_permission_set_inline_policy" "pawserenity_operator_policy" {
  instance_arn       = local.sso_instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.pawserenity_operator_permset.arn
  inline_policy      = data.aws_iam_policy_document.operator.json
}

# Stage 2: the group is created by SCIM, not Terraform, so look it up by name.
data "aws_identitystore_group" "operators" {
  count = var.enable_account_assignment ? 1 : 0

  identity_store_id = local.identity_store_id

  alternate_identifier {
    unique_attribute {
      attribute_path  = "DisplayName"
      attribute_value = "pawserenity_operators_group"
    }
  }
}

# Single-account org: this targets the management account (D14 — known deviation).
resource "aws_ssoadmin_account_assignment" "pawserenity_operators_assignment" {
  count = var.enable_account_assignment ? 1 : 0

  instance_arn       = local.sso_instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.pawserenity_operator_permset.arn
  principal_type     = "GROUP"
  principal_id       = data.aws_identitystore_group.operators[0].group_id
  target_type        = "AWS_ACCOUNT"
  target_id          = data.aws_caller_identity.current.account_id

  # Make sure the policy is on the permission set before it is provisioned to the account.
  depends_on = [aws_ssoadmin_permission_set_inline_policy.pawserenity_operator_policy]
}
