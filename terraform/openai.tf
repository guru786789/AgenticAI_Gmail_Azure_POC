resource "azurerm_cognitive_account" "openai" {
  name                = local.names.openai
  resource_group_name = azurerm_resource_group.main.name
  location            = coalesce(var.openai_location, var.location)

  kind     = "OpenAI"
  sku_name = "S0"

  # Entra ID tokens need a custom subdomain. API keys are switched off.
  custom_subdomain_name         = local.names.openai
  local_auth_enabled            = false
  public_network_access_enabled = true

  network_acls {
    default_action = var.enable_private_networking ? "Deny" : "Allow"
    ip_rules       = var.enable_private_networking ? var.allowed_ip_ranges : []
  }

  tags = local.tags
}

resource "azurerm_cognitive_deployment" "nlp" {
  name                 = var.openai_deployment_name
  cognitive_account_id = azurerm_cognitive_account.openai.id

  # Stay on the tested version until Azure retires it, then move to the default.
  version_upgrade_option = "OnceCurrentVersionExpired"

  model {
    format  = "OpenAI"
    name    = var.openai_model_name
    version = var.openai_model_version
  }

  sku {
    name     = var.openai_deployment_sku
    capacity = var.openai_deployment_capacity
  }
}
