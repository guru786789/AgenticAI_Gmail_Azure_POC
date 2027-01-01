# The Function App identity. It is separate from the Logic App identity, which is
# system-assigned (logicapp.tf), so each side holds only the access it needs.
resource "azurerm_user_assigned_identity" "function" {
  name                = local.names.identity
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  tags                = local.tags
}

# Microsoft Graph permissions are NOT granted here. Terraform would need
# AppRoleAssignment.ReadWrite.All, which lets its holder grant itself any Graph
# permission. A directory administrator runs scripts/grant-graph-permissions.ps1
# once instead.
