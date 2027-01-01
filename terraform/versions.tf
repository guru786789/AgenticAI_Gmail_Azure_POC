terraform {
  required_version = ">= 1.15.0, < 2.0.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.16"
    }

    # AzAPI (Microsoft's own provider) is used only where AzureRM 5.x cannot do
    # the job with Entra ID authentication. Each use is explained next to the
    # resource: the Function App, the two Storage Tables, the Logic App
    # definition and the Gmail API connection.
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.14"
    }
  }
}
