# Partial configuration. The storage account name is unique per installation, so
# these four values are supplied at `terraform init` time:
#
#   resource_group_name, storage_account_name, container_name, key
#
# CI passes them from GitHub repository variables. Locally, pass them with
# -backend-config (see README, Phase 10).
#
# The backend must already exist: run scripts/bootstrap-backend.ps1 first.
# State locking uses a native blob lease, so no extra resource is needed.
terraform {
  backend "azurerm" {
    # Authenticate to the state blob with Entra ID. Access keys are never used;
    # the bootstrap script disables them on the account.
    use_azuread_auth = true
  }
}
