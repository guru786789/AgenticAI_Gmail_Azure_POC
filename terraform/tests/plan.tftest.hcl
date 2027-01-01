# Plans the whole configuration against mocked providers. It needs no Azure
# access:  terraform init -backend=false ; terraform test

# Fixed here so that edits to poc.auto.tfvars do not change what is tested.
variables {
  enable_private_networking = false
  gmail_connection_name     = ""
  logic_app_enabled         = false
}

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      subscription_id = "00000000-0000-0000-0000-000000000000"
      tenant_id       = "11111111-1111-1111-1111-111111111111"
    }
  }

  mock_resource "azurerm_resource_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc"
    }
  }

  mock_resource "azurerm_storage_account" {
    defaults = {
      id                     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.Storage/storageAccounts/stmock"
      primary_blob_endpoint  = "https://stmock.blob.core.windows.net/"
      primary_queue_endpoint = "https://stmock.queue.core.windows.net/"
      primary_table_endpoint = "https://stmock.table.core.windows.net/"
    }
  }

  mock_resource "azurerm_storage_queue" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.Storage/storageAccounts/stmock/queueServices/default/queues/mock"
    }
  }

  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.ManagedIdentity/userAssignedIdentities/mock"
      principal_id = "22222222-2222-2222-2222-222222222222"
      client_id    = "33333333-3333-3333-3333-333333333333"
    }
  }

  mock_resource "azurerm_cognitive_account" {
    defaults = {
      id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.CognitiveServices/accounts/mock"
      endpoint = "https://mock.openai.azure.com/"
    }
  }

  mock_resource "azurerm_key_vault" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.KeyVault/vaults/mock"
    }
  }

  mock_resource "azurerm_log_analytics_workspace" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.OperationalInsights/workspaces/mock"
    }
  }

  mock_resource "azurerm_application_insights" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.Insights/components/mock"
    }
  }

  mock_resource "azurerm_service_plan" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.Web/serverFarms/mock"
    }
  }

  mock_resource "azurerm_monitor_action_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.Insights/actionGroups/mock"
    }
  }

  mock_resource "azurerm_virtual_network" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.Network/virtualNetworks/mock"
    }
  }

  mock_resource "azurerm_subnet" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.Network/virtualNetworks/mock/subnets/mock"
    }
  }

  mock_resource "azurerm_private_dns_zone" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.Network/privateDnsZones/mock"
    }
  }
}

mock_provider "azapi" {}

override_resource {
  target = azapi_resource.table
  values = {
    id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.Storage/storageAccounts/stmock/tableServices/default/tables/mock"
  }
}

override_resource {
  target = azapi_resource.gmail_connection
  values = {
    id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.Web/connections/mock"
  }
}

override_resource {
  target = azapi_resource.logic_app
  values = {
    id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.Logic/workflows/mock"
    identity = { principal_id = "44444444-4444-4444-4444-444444444444" }
  }
}

override_resource {
  target = azapi_resource.function_app
  values = {
    id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-entra-agentic-poc/providers/Microsoft.Web/sites/mock"
    output = {
      properties = { defaultHostName = "mock.azurewebsites.net" }
    }
  }
}

run "defaults" {
  command = apply

  assert {
    condition     = can(regex("^stentraagentic[0-9a-f]{6}$", azurerm_storage_account.main.name))
    error_message = "Storage account name is wrong."
  }

  assert {
    condition     = length(azurerm_key_vault.main.name) <= 24 && length(azapi_resource.function_app.name) <= 32
    error_message = "A generated name is too long."
  }

  assert {
    condition     = !azurerm_storage_account.main.shared_access_key_enabled && !azurerm_cognitive_account.openai.local_auth_enabled
    error_message = "Key-based access must stay disabled."
  }

  assert {
    condition     = azapi_resource.logic_app.body.properties.state == "Disabled"
    error_message = "The Logic App must stay disabled until Gmail is authorized."
  }

  assert {
    condition     = toset([for q in azurerm_storage_queue.main : q.name]) == toset(["gmail-nlp-requests", "orchestrator-requests"])
    error_message = "Queue names are wrong."
  }

  assert {
    condition     = length(azurerm_private_endpoint.main) == 0 && azurerm_storage_account_network_rules.main.default_action == "Allow"
    error_message = "Private networking must be off by default."
  }

  assert {
    condition = alltrue([
      for name in [
        "AZURE_OPENAI_ENDPOINT", "AZURE_OPENAI_DEPLOYMENT", "AZURE_CLIENT_ID", "STORAGE_ACCOUNT_NAME",
        "GMAIL_QUEUE_NAME", "ORCHESTRATOR_QUEUE_NAME", "WORKFLOW_TABLE_NAME", "VALIDATION_TABLE_NAME",
      ] : contains(keys(local.function_app_settings), name)
    ])
    error_message = "A required application setting is missing."
  }
}

run "private_networking_and_all_options" {
  command = apply

  variables {
    enable_private_networking = true
    allowed_ip_ranges         = ["203.0.113.10"]
    alert_email               = "ops@example.com"
    operator_object_ids       = ["55555555-5555-5555-5555-555555555555"]
    gmail_connection_name     = "gmail-1"
    logic_app_enabled         = true
    authorized_requesters = {
      "ann@example.com" = { allowed_groups = ["*"] }
    }
  }

  assert {
    condition     = length(azurerm_private_endpoint.main) == 5 && azurerm_storage_account_network_rules.main.default_action == "Deny"
    error_message = "Private networking is incomplete."
  }

  assert {
    condition     = endswith(azapi_resource.logic_app.body.properties.parameters["$connections"].value.gmail.connectionId, "/connections/gmail-1")
    error_message = "The workflow must use the authorized connection."
  }

  assert {
    condition     = azapi_resource.logic_app.body.properties.state == "Enabled"
    error_message = "The Logic App must be enabled."
  }
}

run "cannot_enable_without_gmail" {
  command = plan

  variables {
    logic_app_enabled = true
  }

  expect_failures = [azapi_resource.logic_app]
}
