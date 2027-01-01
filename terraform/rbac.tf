# If you add a role here, also add it to $AssignableRoles in
# scripts/setup-github-oidc.ps1. The pipeline may assign only the roles listed there.

# ---------------------------------------------------------------------------
# Function App identity
# ---------------------------------------------------------------------------

# The Functions host needs these two at account level: it creates its own
# containers for locks, and it creates the "-poison" queues on demand.
resource "azurerm_role_assignment" "function_storage" {
  for_each = toset([
    "Storage Blob Data Owner",
    "Storage Queue Data Contributor",
  ])

  scope                = azurerm_storage_account.main.id
  role_definition_name = each.value
  principal_id         = azurerm_user_assigned_identity.function.principal_id
  principal_type       = "ServicePrincipal"
}

# Application data: only the two tables, not the whole account.
resource "azurerm_role_assignment" "function_tables" {
  for_each = local.tables

  scope                = azapi_resource.table[each.key].id
  role_definition_name = "Storage Table Data Contributor"
  principal_id         = azurerm_user_assigned_identity.function.principal_id
  principal_type       = "ServicePrincipal"
}

# Inference only. This role cannot read keys or change deployments.
resource "azurerm_role_assignment" "function_openai" {
  scope                = azurerm_cognitive_account.openai.id
  role_definition_name = "Cognitive Services OpenAI User"
  principal_id         = azurerm_user_assigned_identity.function.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "function_key_vault" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.function.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "function_app_insights" {
  scope                = azurerm_application_insights.main.id
  role_definition_name = "Monitoring Metrics Publisher"
  principal_id         = azurerm_user_assigned_identity.function.principal_id
  principal_type       = "ServicePrincipal"
}

# ---------------------------------------------------------------------------
# Logic App identity: add to one queue, read one table
# ---------------------------------------------------------------------------

resource "azurerm_role_assignment" "logic_app_queue" {
  scope                = azurerm_storage_queue.main["gmail"].id
  role_definition_name = "Storage Queue Data Message Sender"
  principal_id         = azapi_resource.logic_app.identity[0].principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "logic_app_results" {
  scope                = azapi_resource.table["validation"].id
  role_definition_name = "Storage Table Data Reader"
  principal_id         = azapi_resource.logic_app.identity[0].principal_id
  principal_type       = "ServicePrincipal"
}

# ---------------------------------------------------------------------------
# Optional: people who test and inspect the POC
# ---------------------------------------------------------------------------

resource "azurerm_role_assignment" "operator_queues" {
  for_each = var.operator_object_ids

  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Queue Data Contributor"
  principal_id         = each.value
}

resource "azurerm_role_assignment" "operator_tables" {
  for_each = var.operator_object_ids

  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Table Data Reader"
  principal_id         = each.value
}
