terraform {
  required_version = ">= 1.5.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = ">= 5.0" # v5 argument names (e.g. application_insights.local_authentication_enabled)
    }
    archive = {
      source  = "hashicorp/archive"
      version = ">= 2.4"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.5"
    }
  }
}

# Authenticates with the Azure CLI login (az login) or ARM_* environment variables.
# azurerm has no default_tags; var.tags is passed to the module and set on every resource.
provider "azurerm" {
  features {}

  subscription_id = var.subscription_id # null -> ARM_SUBSCRIPTION_ID / az CLI default

  # The storage account has shared-key access disabled.
  storage_use_azuread = true
}
