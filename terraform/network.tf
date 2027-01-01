# Everything here except the storage rules exists only when
# enable_private_networking is true.

locals {
  private_endpoints = var.enable_private_networking ? {
    blob = {
      resource_id = azurerm_storage_account.main.id
      subresource = "blob"
      dns_zone    = "privatelink.blob.core.windows.net"
    }
    queue = {
      resource_id = azurerm_storage_account.main.id
      subresource = "queue"
      dns_zone    = "privatelink.queue.core.windows.net"
    }
    table = {
      resource_id = azurerm_storage_account.main.id
      subresource = "table"
      dns_zone    = "privatelink.table.core.windows.net"
    }
    openai = {
      resource_id = azurerm_cognitive_account.openai.id
      subresource = "account"
      dns_zone    = "privatelink.openai.azure.com"
    }
    keyvault = {
      resource_id = azurerm_key_vault.main.id
      subresource = "vault"
      dns_zone    = "privatelink.vaultcore.azure.net"
    }
  } : {}
}

resource "azurerm_virtual_network" "main" {
  count = var.enable_private_networking ? 1 : 0

  name                = local.names.vnet
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  address_space       = [var.vnet_address_space]
  tags                = local.tags
}

resource "azurerm_subnet" "functions" {
  count = var.enable_private_networking ? 1 : 0

  name                 = "snet-functions"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main[0].name
  address_prefixes     = [cidrsubnet(var.vnet_address_space, 2, 0)]

  # Flex Consumption uses this delegation, not Microsoft.Web/serverFarms.
  delegation {
    name = "flex-consumption"

    service_delegation {
      name    = "Microsoft.App/environments"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "private_endpoints" {
  count = var.enable_private_networking ? 1 : 0

  name                 = "snet-private-endpoints"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main[0].name
  address_prefixes     = [cidrsubnet(var.vnet_address_space, 2, 1)]
}

resource "azurerm_private_dns_zone" "main" {
  for_each = local.private_endpoints

  name                = each.value.dns_zone
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "main" {
  for_each = local.private_endpoints

  name                = "link-${each.key}"
  private_dns_zone_id = azurerm_private_dns_zone.main[each.key].id
  virtual_network_id  = azurerm_virtual_network.main[0].id
  tags                = local.tags
}

resource "azurerm_private_endpoint" "main" {
  for_each = local.private_endpoints

  name                = "pe-${each.key}-entra-agentic-poc"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  subnet_id           = azurerm_subnet.private_endpoints[0].id
  tags                = local.tags

  private_service_connection {
    name                           = "psc-${each.key}"
    private_connection_resource_id = each.value.resource_id
    subresource_names              = [each.value.subresource]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "default"
    private_dns_zone_ids = [azurerm_private_dns_zone.main[each.key].id]
  }
}

# With private networking on, storage refuses all traffic except the private
# endpoints, the listed IP ranges and this one Logic App. Consumption Logic Apps
# cannot join a VNet, so a resource instance rule lets the workflow in.
resource "azurerm_storage_account_network_rules" "main" {
  storage_account_id = azurerm_storage_account.main.id
  default_action     = var.enable_private_networking ? "Deny" : "Allow"
  bypass             = ["None"]
  ip_rules           = var.enable_private_networking ? var.allowed_ip_ranges : []

  dynamic "private_link_access" {
    for_each = var.enable_private_networking ? [azapi_resource.logic_app.id] : []

    content {
      endpoint_resource_id = private_link_access.value
    }
  }

  # Close the public path only after the private one works.
  depends_on = [azurerm_private_endpoint.main]
}
