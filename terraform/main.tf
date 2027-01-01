data "azurerm_client_config" "current" {}

locals {
  project = "entra-agentic"

  # Deterministic suffix. It is a hash of stable inputs, so every plan, every
  # machine and even a rebuilt state file produce the same resource names.
  suffix = substr(sha256(join("/", [
    data.azurerm_client_config.current.subscription_id,
    local.project,
    var.environment,
    var.name_suffix_salt,
  ])), 0, 6)

  names = {
    storage_account  = "stentraagentic${local.suffix}"
    function_app     = "func-entra-agentic-poc-${local.suffix}"
    function_plan    = "asp-entra-agentic-poc"
    logic_app        = "logic-gmail-entra-poc"
    gmail_connection = "gmail-placeholder"
    identity         = "id-entra-agentic-poc"
    openai           = "aoai-entra-agentic-${local.suffix}"
    key_vault        = "kv-entra-agentic-${local.suffix}"
    log_analytics    = "log-entra-agentic-poc"
    app_insights     = "appi-entra-agentic-poc"
    vnet             = "vnet-entra-agentic-poc"
  }

  queues = {
    gmail        = "gmail-nlp-requests"
    orchestrator = "orchestrator-requests"
  }

  tables = {
    workflow   = "AgentWorkflowState"
    validation = "ValidationResults"
  }

  tags = merge(
    {
      project     = "entra-agentic-ai-poc"
      environment = var.environment
      managed_by  = "terraform"
    },
    var.tags,
  )
}

resource "azurerm_resource_group" "main" {
  name     = var.resource_group_name
  location = var.location
  tags     = local.tags
}
