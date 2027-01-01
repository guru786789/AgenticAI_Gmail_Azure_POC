locals {
  gmail_managed_api_id = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/providers/Microsoft.Web/locations/${azurerm_resource_group.main.location}/managedApis/gmail"

  # Use the connection that a person authorized, or the placeholder until then.
  gmail_connection_name = var.gmail_connection_name != "" ? var.gmail_connection_name : azapi_resource.gmail_connection.name
  gmail_connection_id   = "${azurerm_resource_group.main.id}/providers/Microsoft.Web/connections/${local.gmail_connection_name}"
}

# An UNAUTHORIZED placeholder. Google OAuth consent needs a person in a browser,
# so Terraform cannot finish it. The placeholder only lets the workflow deploy.
# AzAPI is used so that plan does not have to look the connector up.
resource "azapi_resource" "gmail_connection" {
  type      = "Microsoft.Web/connections@2016-06-01"
  parent_id = azurerm_resource_group.main.id
  name      = local.names.gmail_connection
  location  = azurerm_resource_group.main.location
  tags      = local.tags

  body = {
    properties = {
      displayName = "Gmail (placeholder, not authorized)"
      api = {
        id = local.gmail_managed_api_id
      }
    }
  }

  # Azure adds status fields to this object after creation.
  lifecycle {
    ignore_changes = [body]
  }
}

# azurerm_logic_app_workflow cannot take a whole workflow definition; it needs one
# resource per action. AzAPI deploys logic-app/workflow.json exactly as written.
resource "azapi_resource" "logic_app" {
  type      = "Microsoft.Logic/workflows@2019-05-01"
  parent_id = azurerm_resource_group.main.id
  name      = local.names.logic_app
  location  = azurerm_resource_group.main.location
  tags      = local.tags

  # System-assigned on purpose: the Logic Apps HTTP action can pass a storage
  # firewall only with this identity type.
  identity {
    type = "SystemAssigned"
  }

  body = {
    properties = {
      state      = var.logic_app_enabled ? "Enabled" : "Disabled"
      definition = jsondecode(file("${path.module}/../logic-app/workflow.json"))
      parameters = {
        "$connections" = {
          value = {
            gmail = {
              connectionId   = local.gmail_connection_id
              connectionName = local.gmail_connection_name
              id             = local.gmail_managed_api_id
            }
          }
        }
        queueMessagesUrl = {
          value = "${azurerm_storage_account.main.primary_queue_endpoint}${azurerm_storage_queue.main["gmail"].name}/messages"
        }
        resultsTableUrl = {
          value = "${azurerm_storage_account.main.primary_table_endpoint}${azapi_resource.table["validation"].name}()"
        }
        subjectFilter = {
          value = var.gmail_subject_filter
        }
      }
    }
  }

  lifecycle {
    precondition {
      condition     = !var.logic_app_enabled || var.gmail_connection_name != ""
      error_message = "Set gmail_connection_name to your authorized Gmail connection before you set logic_app_enabled = true."
    }
  }
}
