terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.0"
    }
  }
}

provider "aws" {
  region = var.aws_region

  # Canonical tags. Resources that are NOT Pawserenity (the control
  # instance) override these keys explicitly.
  default_tags {
    tags = local.pawserenity_tags
  }
}

provider "azuread" {
  tenant_id = var.entra_tenant_id
}

locals {
  pawserenity_tags = {
    Project     = var.tag_project
    Environment = var.tag_environment
    Application = var.tag_application
  }
}

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
