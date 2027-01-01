# ---------------------------------------------------------------------------
# General
# ---------------------------------------------------------------------------

variable "location" {
  description = "Azure region for every resource except Azure OpenAI."
  type        = string
  default     = "eastus2"
}

variable "environment" {
  description = "Environment name. Used in tags and in the unique name suffix."
  type        = string
  default     = "poc"

  validation {
    condition     = can(regex("^[a-z0-9]{2,8}$", var.environment))
    error_message = "environment must be 2-8 lowercase letters or digits."
  }
}

variable "resource_group_name" {
  description = "Name of the resource group that holds the workload."
  type        = string
  default     = "rg-entra-agentic-poc"
}

variable "name_suffix_salt" {
  description = "Changes the generated name suffix. Set it only if a generated name is already taken globally. Changing it later re-creates resources."
  type        = string
  default     = ""
}

variable "tags" {
  description = "Extra tags, merged with the standard tags."
  type        = map(string)
  default     = {}
}

# ---------------------------------------------------------------------------
# Storage
# ---------------------------------------------------------------------------

variable "storage_replication_type" {
  description = "Storage redundancy. LRS is enough for the POC; use ZRS for production."
  type        = string
  default     = "LRS"

  validation {
    condition     = contains(["LRS", "ZRS", "GRS", "GZRS"], var.storage_replication_type)
    error_message = "storage_replication_type must be LRS, ZRS, GRS or GZRS."
  }
}

variable "blob_soft_delete_days" {
  description = "Days to keep deleted deployment packages."
  type        = number
  default     = 7
}

variable "result_retention_days" {
  description = "Days to keep rows in AgentWorkflowState and ValidationResults. A daily timer function deletes older rows, because Table Storage has no built-in expiry."
  type        = number
  default     = 30

  validation {
    condition     = var.result_retention_days >= 1 && var.result_retention_days <= 365
    error_message = "result_retention_days must be between 1 and 365."
  }
}

# ---------------------------------------------------------------------------
# Networking
# ---------------------------------------------------------------------------

variable "enable_private_networking" {
  description = "false: public endpoints that accept only Entra ID tokens (low cost). true: adds a VNet, private endpoints and deny-by-default firewalls (about five private endpoints of extra cost)."
  type        = bool
  default     = false
}

variable "vnet_address_space" {
  description = "VNet range, used when enable_private_networking is true. Must be a /24 or larger."
  type        = string
  default     = "10.60.0.0/24"
}

variable "allowed_ip_ranges" {
  description = "Public IPv4 addresses or CIDR ranges that may reach Storage, Key Vault and Azure OpenAI when enable_private_networking is true. Write single addresses without /32."
  type        = list(string)
  default     = []
}

# ---------------------------------------------------------------------------
# Azure OpenAI
# ---------------------------------------------------------------------------

variable "openai_location" {
  description = "Region for Azure OpenAI. null uses var.location."
  type        = string
  default     = null
}

variable "openai_model_name" {
  description = "Model to deploy. It must support structured outputs on the Chat Completions API."
  type        = string
  default     = "gpt-6-luna"
}

variable "openai_model_version" {
  description = "Model version. Check that your region and subscription offer it before you apply (README, Phase 2)."
  type        = string
  default     = "2026-09-22"
}

variable "openai_deployment_name" {
  description = "Name the application uses to call the model."
  type        = string
  default     = "nlp-intent"
}

variable "openai_deployment_sku" {
  description = "Deployment type. GlobalStandard has the widest availability. Use DataZoneStandard or Standard if data must stay in a zone or region."
  type        = string
  default     = "GlobalStandard"

  validation {
    condition     = contains(["GlobalStandard", "DataZoneStandard", "Standard"], var.openai_deployment_sku)
    error_message = "openai_deployment_sku must be GlobalStandard, DataZoneStandard or Standard (the pay-per-token types)."
  }
}

variable "openai_deployment_capacity" {
  description = "Throughput in thousands of tokens per minute. It is a rate limit drawn from your quota, not a fixed charge."
  type        = number
  default     = 10

  validation {
    condition     = var.openai_deployment_capacity >= 1
    error_message = "openai_deployment_capacity must be at least 1."
  }
}

# ---------------------------------------------------------------------------
# Azure Functions
# ---------------------------------------------------------------------------

variable "python_version" {
  description = "Python version for the Function App. Keep it equal to PYTHON_VERSION in function-deploy.yml."
  type        = string
  default     = "3.13"

  validation {
    condition     = contains(["3.13", "3.14"], var.python_version)
    error_message = "python_version must be 3.13 or 3.14 (azure-functions 2.x needs 3.13 or later)."
  }
}

variable "function_instance_memory_mb" {
  description = "Memory of each Flex Consumption instance."
  type        = number
  default     = 2048

  validation {
    condition     = contains([512, 2048, 4096], var.function_instance_memory_mb)
    error_message = "function_instance_memory_mb must be 512, 2048 or 4096."
  }
}

variable "function_maximum_instance_count" {
  description = "Upper limit for scale-out. This also limits the worst-case cost."
  type        = number
  default     = 40
}

variable "authorized_requesters" {
  description = <<-EOT
    Who may ask for validations, keyed by sender address. An empty map denies everyone.
    allowed_groups holds group display names or object IDs; ["*"] allows every group.
  EOT
  type = map(object({
    allowed_groups  = list(string)
    allowed_intents = optional(list(string), ["check_group_membership", "check_group_exists"])
  }))
  default   = {}
  sensitive = true

  validation {
    condition = alltrue(flatten([
      for requester in values(var.authorized_requesters) : [
        for intent in requester.allowed_intents :
        contains(["check_group_membership", "check_group_exists"], intent)
      ]
    ]))
    error_message = "allowed_intents may contain only check_group_membership and check_group_exists. All operations are read-only."
  }
}

# ---------------------------------------------------------------------------
# Logic App
# ---------------------------------------------------------------------------

variable "logic_app_enabled" {
  description = "Keep false until the Gmail connection has been authorized by hand (README, Phase 12)."
  type        = bool
  default     = false
}

variable "gmail_connection_name" {
  description = "Name of the Gmail API connection that you authorized in the designer, for example gmail-1. Empty uses the unauthorized placeholder that Terraform creates."
  type        = string
  default     = ""

  validation {
    condition     = can(regex("^[A-Za-z0-9._()-]{0,80}$", var.gmail_connection_name))
    error_message = "gmail_connection_name must be the connection's resource name, not its full ID."
  }
}

variable "gmail_subject_filter" {
  description = "Only emails whose subject contains this text are processed. It keeps unrelated mail out of Azure and stops reply loops."
  type        = string
  default     = "ENTRA-VALIDATE"

  validation {
    condition     = length(trimspace(var.gmail_subject_filter)) >= 5 && !strcontains(lower("Entra ID validation report"), lower(var.gmail_subject_filter))
    error_message = "gmail_subject_filter needs at least 5 characters and must not match the report subject, or the workflow would answer its own emails."
  }
}

# ---------------------------------------------------------------------------
# Key Vault, monitoring, operators
# ---------------------------------------------------------------------------

variable "key_vault_purge_protection_enabled" {
  description = "Blocks permanent deletion during the retention period. Cannot be turned off once on."
  type        = bool
  default     = true
}

variable "key_vault_soft_delete_retention_days" {
  description = "Soft-delete retention. Cannot be changed after creation. Use 90 for production."
  type        = number
  default     = 7

  validation {
    condition     = var.key_vault_soft_delete_retention_days >= 7 && var.key_vault_soft_delete_retention_days <= 90
    error_message = "key_vault_soft_delete_retention_days must be between 7 and 90."
  }
}

variable "log_retention_days" {
  description = "Retention in Log Analytics and Application Insights."
  type        = number
  default     = 30

  validation {
    condition     = contains([30, 60, 90, 120, 180, 270, 365], var.log_retention_days)
    error_message = "log_retention_days must be 30, 60, 90, 120, 180, 270 or 365."
  }
}

variable "log_daily_quota_gb" {
  description = "Daily ingestion cap for Log Analytics. Protects the POC from a runaway log bill."
  type        = number
  default     = 1
}

variable "alert_email" {
  description = "Address for operational alerts. Empty creates no alerts."
  type        = string
  default     = ""
}

variable "operator_object_ids" {
  description = "Entra object IDs of users or groups that may read the tables and add test messages to the queues. Leave empty in production."
  type        = set(string)
  default     = []
}
