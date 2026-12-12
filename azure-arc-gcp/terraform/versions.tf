terraform {
  required_version = ">= 1.6"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 7.0"
    }
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.0"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.12"
    }
  }
}

provider "google" {
  project = var.gcp_project
  region  = var.gcp_region
  zone    = var.gcp_zone
}

provider "azurerm" {
  subscription_id = var.azure_subscription_id
  tenant_id       = var.entra_tenant_id

  # Arc needs these; they are not in azurerm's default "core" set.
  resource_provider_registrations = "none"
  resource_providers_to_register = [
    "Microsoft.HybridCompute",
    "Microsoft.GuestConfiguration",
    "Microsoft.HybridConnectivity",
  ]

  features {}
}

provider "azuread" {
  tenant_id = var.entra_tenant_id
}

data "azurerm_client_config" "current" {}
