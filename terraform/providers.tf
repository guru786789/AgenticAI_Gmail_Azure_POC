# Subscription, tenant and client IDs are never written here. They come from:
#   CI:    ARM_SUBSCRIPTION_ID, ARM_TENANT_ID, ARM_CLIENT_ID, ARM_USE_OIDC=true
#   Local: ARM_SUBSCRIPTION_ID plus your `az login` session

provider "azurerm" {
  # Use Entra ID for storage data-plane calls. Shared keys are disabled.
  storage_use_azuread = true

  # Resource providers are registered once by scripts/bootstrap-backend.ps1, so
  # the pipeline identity does not need permission to register them.
  resource_provider_registrations = "none"

  features {
    key_vault {
      # The vault name is deterministic, so a re-created environment recovers
      # its soft-deleted vault instead of failing on a name clash.
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = true
    }

    cognitive_account {
      # Free the account name and its model quota when the POC is destroyed.
      purge_soft_delete_on_destroy = true
    }
  }
}

provider "azapi" {
  skip_provider_registration = true
}
