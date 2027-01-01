resource "azurerm_storage_account" "main" {
  name                = local.names.storage_account
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location

  account_kind             = "StorageV2"
  account_tier             = "Standard"
  account_replication_type = var.storage_replication_type

  https_traffic_only_enabled = true
  min_tls_version            = "TLS1_2"

  # Identity-only access: account keys and the SAS tokens signed with them are
  # rejected, and no container can be made public.
  shared_access_key_enabled       = false
  default_to_oauth_authentication = true
  allow_nested_items_to_be_public = false
  local_user_enabled              = false

  # Firewall rules live in network.tf. They reference the Logic App, and keeping
  # them apart avoids a dependency cycle.
  public_network_access = "Enabled"

  blob_properties {
    delete_retention_policy {
      days = var.blob_soft_delete_days
    }
    container_delete_retention_policy {
      days = var.blob_soft_delete_days
    }
  }

  tags = local.tags

  lifecycle {
    ignore_changes = [network_rules]
  }
}

# Flex Consumption keeps the Function App deployment package here.
resource "azurerm_storage_container" "function_packages" {
  name                  = "function-packages"
  storage_account_id    = azurerm_storage_account.main.id
  container_access_type = "private"
}

resource "azurerm_storage_queue" "main" {
  for_each = local.queues

  name               = each.value
  storage_account_id = azurerm_storage_account.main.id
}

# azurerm_storage_table calls the table data plane. That would need a data role
# for the pipeline identity and a path through the storage firewall. The ARM
# resource type needs neither.
resource "azapi_resource" "table" {
  for_each = local.tables

  type      = "Microsoft.Storage/storageAccounts/tableServices/tables@2023-05-01"
  parent_id = "${azurerm_storage_account.main.id}/tableServices/default"
  name      = each.value

  body = {
    properties = {}
  }
}
