# Flex Consumption (FC1): pay per execution, scales to zero, supports VNet
# integration and identity-based storage. The older Linux Consumption plan stops
# at Python 3.12 and is being retired.
resource "azurerm_service_plan" "function" {
  name                = local.names.function_plan
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  os_type             = "Linux"
  sku_name            = "FC1"
  tags                = local.tags
}

locals {
  function_app_settings = {
    # Application contract
    AZURE_OPENAI_ENDPOINT   = azurerm_cognitive_account.openai.endpoint
    AZURE_OPENAI_DEPLOYMENT = azurerm_cognitive_deployment.nlp.name
    AZURE_CLIENT_ID         = azurerm_user_assigned_identity.function.client_id
    STORAGE_ACCOUNT_NAME    = azurerm_storage_account.main.name
    GMAIL_QUEUE_NAME        = azurerm_storage_queue.main["gmail"].name
    ORCHESTRATOR_QUEUE_NAME = azurerm_storage_queue.main["orchestrator"].name
    WORKFLOW_TABLE_NAME     = azapi_resource.table["workflow"].name
    VALIDATION_TABLE_NAME   = azapi_resource.table["validation"].name
    AUTHORIZED_REQUESTERS   = jsonencode(var.authorized_requesters)
    RESULT_RETENTION_DAYS   = tostring(var.result_retention_days)

    # Identity-based connection for the Functions host and the queue triggers.
    # There is no AzureWebJobsStorage connection string anywhere.
    AzureWebJobsStorage__accountName = azurerm_storage_account.main.name
    AzureWebJobsStorage__credential  = "managedidentity"
    AzureWebJobsStorage__clientId    = azurerm_user_assigned_identity.function.client_id

    # The connection string only names the destination. Key-based ingestion is
    # disabled, so telemetry is accepted only with the identity's token.
    APPLICATIONINSIGHTS_CONNECTION_STRING     = azurerm_application_insights.main.connection_string
    APPLICATIONINSIGHTS_AUTHENTICATION_STRING = "ClientId=${azurerm_user_assigned_identity.function.client_id};Authorization=AAD"
  }
}

# Why azapi and not azurerm_function_app_flex_consumption: in AzureRM 5.16 that
# resource always adds an AzureWebJobsStorage connection string with an empty
# key, even with managed identity. It overrides the identity-based settings above
# and breaks the host and the queue triggers.
# https://github.com/hashicorp/terraform-provider-azurerm/issues/29149
resource "azapi_resource" "function_app" {
  type      = "Microsoft.Web/sites@2024-04-01"
  parent_id = azurerm_resource_group.main.id
  name      = local.names.function_app
  location  = azurerm_resource_group.main.location
  tags      = local.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.function.id]
  }

  body = {
    kind = "functionapp,linux"
    properties = {
      serverFarmId              = azurerm_service_plan.function.id
      httpsOnly                 = true
      keyVaultReferenceIdentity = azurerm_user_assigned_identity.function.id
      virtualNetworkSubnetId    = var.enable_private_networking ? azurerm_subnet.functions[0].id : null

      functionAppConfig = {
        deployment = {
          storage = {
            type  = "blobContainer"
            value = "${azurerm_storage_account.main.primary_blob_endpoint}${azurerm_storage_container.function_packages.name}"
            authentication = {
              type                           = "UserAssignedIdentity"
              userAssignedIdentityResourceId = azurerm_user_assigned_identity.function.id
            }
          }
        }
        runtime = {
          name    = "python"
          version = var.python_version
        }
        scaleAndConcurrency = {
          instanceMemoryMB     = var.function_instance_memory_mb
          maximumInstanceCount = var.function_maximum_instance_count
        }
      }

      siteConfig = {
        minTlsVersion    = "1.2"
        scmMinTlsVersion = "1.2"
        appSettings = [
          for name in sort(keys(local.function_app_settings)) : {
            name  = name
            value = local.function_app_settings[name]
          }
        ]
      }
    }
  }

  response_export_values = ["properties.defaultHostName"]

  # The host reads storage as soon as it starts, so its roles
  # (and, when used, its private endpoints) must exist first.
  depends_on = [
    azurerm_role_assignment.function_storage,
    azurerm_role_assignment.function_tables,
    azurerm_role_assignment.function_openai,
    azurerm_role_assignment.function_key_vault,
    azurerm_role_assignment.function_app_insights,
    azurerm_private_endpoint.main,
    azurerm_private_dns_zone_virtual_network_link.main,
  ]
}

# Turn off username/password publishing. Deployments use Entra ID tokens only.
# These child resources always exist, so they are updated, not created.
resource "azapi_update_resource" "basic_publishing" {
  for_each = toset(["scm", "ftp"])

  type      = "Microsoft.Web/sites/basicPublishingCredentialsPolicies@2024-04-01"
  parent_id = azapi_resource.function_app.id
  name      = each.value

  body = {
    properties = {
      allow = false
    }
  }
}
