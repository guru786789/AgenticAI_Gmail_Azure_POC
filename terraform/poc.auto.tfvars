# Settings for the POC environment. Committed on purpose: changes go through a
# pull request, and both CI and local runs load this file automatically.
#
# Put nothing personal or secret here. AUTHORIZED_REQUESTERS, ALERT_EMAIL and
# OPERATOR_OBJECT_IDS come from GitHub settings (README, Phase 8).

location = "eastus2"

# Confirm availability and quota first (README, Phase 2).
openai_model_name          = "gpt-6-luna"
openai_model_version       = "2026-09-22"
openai_deployment_sku      = "GlobalStandard"
openai_deployment_capacity = 10

# true adds a VNet, private endpoints and deny-by-default firewalls.
enable_private_networking = false

# Change both after you authorize Gmail (README, Phase 12).
gmail_connection_name = ""
logic_app_enabled     = false
