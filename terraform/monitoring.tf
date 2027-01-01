resource "azurerm_log_analytics_workspace" "main" {
  name                         = local.names.log_analytics
  resource_group_name          = azurerm_resource_group.main.name
  location                     = azurerm_resource_group.main.location
  sku                          = "PerGB2018"
  retention_in_days            = var.log_retention_days
  daily_quota_gb               = var.log_daily_quota_gb
  local_authentication_enabled = false
  tags                         = local.tags
}

resource "azurerm_application_insights" "main" {
  name                = local.names.app_insights
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  workspace_id        = azurerm_log_analytics_workspace.main.id
  application_type    = "web"
  retention_in_days   = var.log_retention_days

  # Accept telemetry only with an Entra ID token.
  local_authentication_enabled = false
  ip_masking_enabled           = true

  tags = local.tags
}

# Run and action status. Email content is not included, because workflow.json
# marks those inputs and outputs as secure.
resource "azurerm_monitor_diagnostic_setting" "logic_app" {
  name                       = "to-log-analytics"
  target_resource_id         = azapi_resource.logic_app.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

  enabled_log {
    category = "WorkflowRuntime"
  }
}

resource "azurerm_monitor_diagnostic_setting" "key_vault" {
  name                       = "to-log-analytics"
  target_resource_id         = azurerm_key_vault.main.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

  enabled_log {
    category = "AuditEvent"
  }
}

# ---------------------------------------------------------------------------
# Alerts, created only when alert_email is set
# ---------------------------------------------------------------------------

resource "azurerm_monitor_action_group" "ops" {
  count = var.alert_email != "" ? 1 : 0

  name                = "ag-entra-agentic-poc"
  resource_group_name = azurerm_resource_group.main.name
  short_name          = "entraagent"
  tags                = local.tags

  email_receiver {
    name                    = "operations"
    email_address           = var.alert_email
    use_common_alert_schema = true
  }
}

locals {
  # The event names are written by function-app/agents/telemetry.py.
  alerts = {
    workflow-failures = {
      description = "A request failed for good, or an agent hit an API error."
      severity    = 2
      query       = <<-KQL
        AppTraces
        | where Message startswith "{\"event\""
        | extend event = tostring(parse_json(Message).event)
        | where event in ("workflow_failed", "api_error")
      KQL
    }
    authorization-denied = {
      description = "A sender asked for something they may not see."
      severity    = 3
      query       = <<-KQL
        AppTraces
        | where Message startswith "{\"event\""
        | extend event = tostring(parse_json(Message).event)
        | where event == "authorization_denied"
      KQL
    }
  }
}

resource "azurerm_monitor_scheduled_query_rules_alert_v2" "main" {
  for_each = var.alert_email != "" ? local.alerts : {}

  name                = "alert-${each.key}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  description         = each.value.description
  severity            = each.value.severity

  scopes               = [azurerm_log_analytics_workspace.main.id]
  evaluation_frequency = "PT15M"
  window_duration      = "PT15M"

  # AppTraces does not exist until the app sends its first log line.
  skip_query_validation = true

  criteria {
    query                   = each.value.query
    time_aggregation_method = "Count"
    operator                = "GreaterThan"
    threshold               = 0
  }

  action {
    action_groups = [azurerm_monitor_action_group.ops[0].id]
  }

  tags = local.tags
}
