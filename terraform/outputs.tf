output "resource_group_name" {
  description = "Resource group that holds the workload."
  value       = azurerm_resource_group.main.name
}

output "resource_group_id" {
  value = azurerm_resource_group.main.id
}

output "storage_account_name" {
  value = azurerm_storage_account.main.name
}

output "storage_account_id" {
  value = azurerm_storage_account.main.id
}

output "function_app_name" {
  value = azapi_resource.function_app.name
}

output "function_app_id" {
  value = azapi_resource.function_app.id
}

output "function_app_default_hostname" {
  value = azapi_resource.function_app.output.properties.defaultHostName
}

output "function_identity_client_id" {
  value = azurerm_user_assigned_identity.function.client_id
}

output "function_identity_principal_id" {
  description = "Pass this to scripts/grant-graph-permissions.ps1."
  value       = azurerm_user_assigned_identity.function.principal_id
}

output "openai_endpoint" {
  value = azurerm_cognitive_account.openai.endpoint
}

output "openai_deployment_name" {
  value = azurerm_cognitive_deployment.nlp.name
}

output "openai_resource_id" {
  value = azurerm_cognitive_account.openai.id
}

output "logic_app_name" {
  value = azapi_resource.logic_app.name
}

output "logic_app_id" {
  value = azapi_resource.logic_app.id
}

output "logic_app_enabled" {
  value = var.logic_app_enabled
}

output "key_vault_id" {
  value = azurerm_key_vault.main.id
}

output "key_vault_uri" {
  value = azurerm_key_vault.main.vault_uri
}

output "log_analytics_workspace_id" {
  value = azurerm_log_analytics_workspace.main.id
}

output "application_insights_id" {
  value = azurerm_application_insights.main.id
}
