# Entra ID Agentic AI Validation POC

Terraform, GitHub Actions and Python code for an application that answers one kind of
question by email: "Is this user in this Entra ID group?" and "Does this group exist?"

A request arrives in Gmail, Azure OpenAI extracts the question, plain code checks whether
the sender may ask it, and only then does a read-only agent query Microsoft Graph. The
answer goes back by Gmail.

**Test status.** The code passes `terraform validate`, a mocked plan and apply, the Python
unit tests and the workflow linter. It has not been deployed to a real Azure subscription,
so treat the first apply as a test.

| Phase | Content |
| --- | --- |
| [1](#phase-1-architecture) | Architecture |
| [2](#phase-2-azure-prerequisites) | Azure prerequisites |
| [3](#phase-3-repository-structure) | Repository structure |
| [4](#phase-4-terraform-code) | Terraform code |
| [5](#phase-5-remote-backend-bootstrap) | Remote backend bootstrap |
| [6](#phase-6-github-oidc) | GitHub OIDC |
| [7](#phase-7-github-actions-workflows) | GitHub Actions workflows |
| [8](#phase-8-github-variables-and-permissions) | GitHub variables and permissions |
| [9](#phase-9-deploy-from-vs-code-on-windows) | **Deployment, step by step. Start here.** |
| [10](#phase-10-terraform-validation-commands) | Terraform validation commands |
| [11](#phase-11-running-the-workflows) | Running the workflows |
| [12](#phase-12-gmail-setup-and-verification) | Gmail setup and verification |
| [13](#phase-13-troubleshooting) | Troubleshooting |

## What cannot be automated

| Step | Why | Where |
| --- | --- | --- |
| Create the state storage | Terraform cannot create its own backend | Phase 5, script |
| Create the GitHub identities | The pipeline cannot create the identity it runs as | Phase 6, script |
| Get model access and quota | Microsoft grants these per subscription | Phase 2 |
| Grant Microsoft Graph permissions | Needs a directory administrator. Giving Terraform this power would let the pipeline grant itself any permission | Phase 12, script |
| Create the Google OAuth app and sign in to Gmail | Google requires a person to consent in a browser | Phase 12, by hand |

---

## Phase 1: Architecture

```text
Gmail
  |  poll every 3 minutes, only mail whose subject contains ENTRA-VALIDATE
  v
Logic App (Consumption) ---- system-assigned identity
  |  POST JSON
  v
Queue: gmail-nlp-requests
  v
+-- Function App (Flex Consumption, Python) -- identity id-entra-agentic-poc --+
|  NLP Agent ----------------> Azure OpenAI (structured JSON)                  |
|     v                                                                        |
|  Queue: orchestrator-requests                                                |
|     v                                                                        |
|  Orchestrator                                                                |
|     1. Authentication and Authorization Agent   denied --> report, stop      |
|     2. Resource Validation Agent --------------> Microsoft Graph (read-only) |
|     3. Report Generator                                                      |
+------------------------------------------------------------------------------+
  v
Tables: AgentWorkflowState, ValidationResults
  v
Logic App reads the report (same run) and sends it by Gmail
```

**Authorization comes first, in code.** The orchestrator calls the validation agent only
with a positive decision. The validation agent checks again that the decision is positive
and belongs to exactly that request, and refuses otherwise. No model takes part in this.

**A Gmail sender is not an Entra identity.** A From address can be forged. It is only a
key into the `AUTHORIZED_REQUESTERS` allow-list. Reports go to the address in that list,
so someone who forges it can trigger a read but does not receive the answer. Strangers
get no reply at all. For production, replace this with a signed-in front end.

**The email cannot steer the system.** The model has no tools. It fills in three fields,
and names that do not appear word for word in the email are rejected.

**Duplicates are harmless.** The Gmail message ID is the correlation ID and the key in
`AgentWorkflowState`. A repeated message is recognized and skipped.

**The notification stays in the same Logic App run.** After it queues the request, the
workflow polls `ValidationResults` every 20 seconds and then sends the report. This needs
no extra queue, Logic App or public endpoint.

**Storage Queue, not Service Bus.** The volume is low, order does not matter, and retries
plus poison queues cover failures. Consider Service Bus for sessions, topics or messages
above 64 KB.

### Networking

Public endpoints are on by default, but they accept only Entra ID tokens: account keys,
OpenAI keys and key-based telemetry are all disabled. Setting `enable_private_networking = true`
adds a VNet, five private endpoints and deny-by-default firewalls on Storage, Key Vault
and OpenAI. Private endpoints are billed by the hour, which is why this is a switch.

### Choices that differ from what you might expect

| Choice | Reason |
| --- | --- |
| AzAPI provider for the Function App | In AzureRM 5.16, `azurerm_function_app_flex_consumption` always adds a broken `AzureWebJobsStorage` connection string with identity-based storage ([issue 29149](https://github.com/hashicorp/terraform-provider-azurerm/issues/29149)) |
| AzAPI for the two tables | `azurerm_storage_table` uses the data plane and would need an extra role and a path through the firewall |
| AzAPI for the Logic App | It deploys `workflow.json` as one file. AzureRM needs one resource per action |
| The Logic App calls Queue Storage over HTTP | This signs in with a managed identity, needs no second API connection, and is the documented way through a storage firewall |
| Two GitHub identities | Pull requests can edit workflow files, so they get a read-only identity |
| No Terraform modules | Each resource exists once. Modules would add indirection and no reuse |

---

## Phase 2: Azure prerequisites

1. **A subscription where you are Owner**, or Contributor plus User Access Administrator.
   Only the two setup scripts need this. The pipeline gets less.
2. **The right to register applications** in Entra ID.
3. **A Privileged Role Administrator or Global Administrator** for one script in Phase 12.
4. **Azure OpenAI access, model availability and quota.** Check before the first apply:

   ```powershell
   # Is the model and version offered in the region?
   az cognitiveservices model list --location eastus2 --output json | ConvertFrom-Json |
     Where-Object { $_.model.name -eq 'gpt-6-luna' } |
     ForEach-Object { $_.model } | Select-Object name, version, lifecycleStatus -Unique

   # Is there quota? Compare currentValue with limit. The unit is 1,000 tokens per minute.
   az cognitiveservices usage list --location eastus2 --output json | ConvertFrom-Json |
     Where-Object { $_.name.value -like '*gpt-6-luna*' } |
     Select-Object @{ n = 'name'; e = { $_.name.value } }, currentValue, limit
   ```

   If the model is missing or the limit is 0, choose another model in
   `terraform/poc.auto.tfvars`, or request quota in the Microsoft Foundry portal. Any model
   with structured outputs on Chat Completions works. When this was written, Microsoft
   listed these ([retirement schedule](https://learn.microsoft.com/azure/foundry/openai/concepts/model-retirement-schedule)):

   | Model | Version | Retirement |
   | --- | --- | --- |
   | `gpt-6-luna` (default) | `2026-09-22` | 2028-03-11 |
   | `gpt-5.6-luna` | `2026-07-09` | 2028-01-11 |
   | `gpt-5.4-mini` | `2026-03-17` | 2027-09-21 |
   | `gpt-5-mini` | `2025-08-07` | 2027-07-13 |

   Compare prices on the [pricing page](https://azure.microsoft.com/pricing/details/azure-openai/)
   for your region. `GlobalStandard` may process data in any Azure region. Use
   `DataZoneStandard` or `Standard` if you have residency rules.

5. **A Google account** that can create a Google Cloud project (Phase 12).

### Cost

Flex Consumption, the Logic App, queues, tables and the model are billed by use, and the
Function App scales to zero. The Gmail trigger runs about 14,400 times a month even with no
mail. Log Analytics is capped at 1 GB a day (`log_daily_quota_gb`).

---

## Phase 3: Repository structure

```text
entra-agentic-ai-poc/
|-- .github/
|   |-- dependabot.yml             monthly version updates
|   `-- workflows/
|       |-- terraform-plan.yml
|       |-- terraform-apply.yml
|       `-- function-deploy.yml
|-- terraform/
|   |-- versions.tf  providers.tf  backend.tf  variables.tf  main.tf  outputs.tf
|   |-- storage.tf   identity.tf   openai.tf   functions.tf  logicapp.tf
|   |-- keyvault.tf  monitoring.tf rbac.tf     network.tf
|   |-- poc.auto.tfvars            settings for this environment (committed)
|   |-- terraform.tfvars.example   personal settings for local runs
|   |-- .terraform.lock.hcl        provider checksums (committed)
|   `-- tests/plan.tftest.hcl      plan tests that need no Azure access
|-- function-app/
|   |-- function_app.py            triggers, retries, wiring
|   |-- host.json  requirements.txt  requirements-dev.txt  ruff.toml
|   |-- .funcignore  local.settings.json.example
|   |-- agents/
|   |   |-- nlp_agent.py  orchestrator.py  auth_agent.py  validation_agent.py
|   |   |-- report_generator.py
|   |   `-- config.py  models.py  storage.py  telemetry.py
|   `-- tests/
|-- logic-app/workflow.json
|-- scripts/
|   |-- bootstrap-backend.ps1        Phase 5
|   |-- setup-github-oidc.ps1        Phase 6
|   |-- grant-graph-permissions.ps1  Phase 12
|   `-- test-pipeline.ps1            Phase 12
|-- README.md  .gitignore  .gitattributes
```

---

## Phase 4: Terraform code

Terraform 1.15 or later, AzureRM 5.16 and AzAPI 2.14. `variables.tf` describes every setting.

### Identities and roles

| Identity | Role | Scope |
| --- | --- | --- |
| Function App | Storage Blob Data Owner | storage account (required by the Functions host) |
| Function App | Storage Queue Data Contributor | storage account (the host creates poison queues) |
| Function App | Storage Table Data Contributor | the two tables only |
| Function App | Cognitive Services OpenAI User | the OpenAI account |
| Function App | Key Vault Secrets User | the vault |
| Function App | Monitoring Metrics Publisher | Application Insights |
| Logic App | Storage Queue Data Message Sender | `gmail-nlp-requests` only |
| Logic App | Storage Table Data Reader | `ValidationResults` only |

**Host storage.** `AzureWebJobsStorage__accountName`, `__credential` and `__clientId` make
the host and the queue triggers use the managed identity. The deployment package container
uses the same identity.

**Credentials that remain.** Only Gmail needs any: the Google client secret and refresh
token. Azure stores them inside the API connection. They never reach Terraform, its state or
GitHub. The Application Insights connection string is not a credential here, because
key-based ingestion is off.

### Names

The suffix is the first six characters of a hash over the subscription ID and the
environment name. It does not change between deployments, even if the state is lost. If a
name is already taken, set `name_suffix_salt`.

### Key Vault references

The vault starts empty because nothing needs a secret yet. To use one later:

1. Add the secret to the vault. You need the Key Vault Secrets Officer role for that.
2. Add a line to `function_app_settings` in `functions.tf`:

   ```hcl
   PARTNER_API_KEY = "@Microsoft.KeyVault(SecretUri=${azurerm_key_vault.main.vault_uri}secrets/partner-api-key)"
   ```

The app already has the role and `keyVaultReferenceIdentity`. With private networking on,
users have reported that references fail on Flex Consumption. In that case read the secret
in code with `azure-keyvault-secrets`.

### Data retention

| Data | Kept for | How |
| --- | --- | --- |
| Queue messages (email text) | 1 day | message time-to-live |
| Poison messages | 7 days | default of the Functions host |
| Workflow state and reports | 30 days | daily `purge_expired_data` function, `result_retention_days` |
| Logs | 30 days | `log_retention_days` |
| Deleted deployment packages | 7 days | blob soft delete |

For production, use ZRS storage, 90-day vault retention and a log retention that matches
your audit rules.

---

## Phase 5: Remote backend bootstrap

The backend must exist before `terraform init`. `scripts/bootstrap-backend.ps1`:

- registers the Azure resource providers
- creates `rg-terraform-state`, `stterraformstate<suffix>` and the container `tfstate`
- turns off access keys and public blobs, and requires HTTPS and TLS 1.2
- turns on versioning, 30-day soft delete and a delete lock
- gives you, and only you, access to the state container
- uploads an empty state as `entra-agentic-poc.tfstate`

Locking uses a lease on the state blob. State can contain sensitive values, so give nobody
else access to this container.

---

## Phase 6: GitHub OIDC

GitHub issues a signed token for each job. Entra ID exchanges it for an Azure token when the
token's subject matches a trusted one. No secret is stored.

`scripts/setup-github-oidc.ps1` does all of the following, so you do not have to:

1. **Registers two applications**, `gh-entra-agentic-plan` and `gh-entra-agentic-deploy`.
2. **Creates their service principals.**
3. **Adds federated credentials**, which limit the trust to your repository:

   | Identity | Trusted jobs | Subject ends in |
   | --- | --- | --- |
   | plan | pull requests | `:pull_request` |
   | plan | runs on main | `:ref:refs/heads/main` |
   | deploy | jobs in the environment `poc` | `:environment:poc` |

4. **Assigns roles:**

   | Identity | Role | Scope |
   | --- | --- | --- |
   | plan | Reader | subscription |
   | plan | Storage Blob Data Reader | state container |
   | deploy | Contributor | subscription |
   | deploy | Storage Blob Data Contributor | state container |
   | deploy | Role Based Access Control Administrator, **with a condition** | subscription |

5. **Sets the repository variables** and creates the environment, if the GitHub CLI is signed in.

**Subject format.** Repositories created after July 15, 2026 send numeric IDs, for example
`repo:owner@123/repo@456:pull_request`
([GitHub documentation](https://docs.github.com/actions/reference/openid-connect-reference)).
The script uses this format. For an older repository, add `-SubjectFormat Legacy`.

**Why role assignments need extra rights.** Contributor cannot create role assignments, and
`rbac.tf` needs them. Instead of Owner, the deploy identity gets a role that can only assign
roles, with a condition that allows just the eight roles in the table in Phase 4. It cannot
make itself Owner.

**Why subscription scope.** Terraform creates the resource group. To narrow this, create
`rg-entra-agentic-poc` yourself, run `terraform import azurerm_resource_group.main <id>`,
and move the plan and deploy roles to that group.

**Validate it.** Run **Terraform plan** by hand (Phase 11). If "Azure login (OIDC)" is green,
the trust works.

---

## Phase 7: GitHub Actions workflows

| Workflow | Runs on | Identity | Does |
| --- | --- | --- | --- |
| `terraform-plan.yml` | pull request, manual | plan | init, fmt, validate, test, plan, summary |
| `terraform-apply.yml` | manual with confirmation, optional on main | deploy | init, validate, plan, apply, outputs |
| `function-deploy.yml` | push to main in `function-app/`, manual | deploy | lint, tests, package, deploy, verify |

- Apply runs only from `main`, one at a time, and applies exactly the plan it just made.
- Pull requests from forks are skipped.
- The function workflow checks that the Function App exists. If it does not, a push run
  ends with a warning and a manual run fails.
- Actions are pinned to commits, except `azure/login@v2`, which you asked for by tag.
  Version 2 was written for Node 20, and GitHub now runs it on Node 24. `azure/login@v3`
  is available and takes the same inputs.

---

## Phase 8: GitHub variables and permissions

**Settings > Secrets and variables > Actions.** The OIDC script sets the first eight.

| Variable | Value |
| --- | --- |
| `AZURE_CLIENT_ID` | client ID of the deploy identity |
| `AZURE_PLAN_CLIENT_ID` | client ID of the read-only plan identity |
| `AZURE_TENANT_ID` | tenant ID |
| `AZURE_SUBSCRIPTION_ID` | subscription ID |
| `TF_STATE_RESOURCE_GROUP` | `rg-terraform-state` |
| `TF_STATE_STORAGE_ACCOUNT` | printed by the bootstrap script |
| `TF_STATE_CONTAINER` | `tfstate` |
| `TF_STATE_KEY` | `entra-agentic-poc.tfstate` |
| `OPERATOR_OBJECT_IDS` (optional) | JSON list of people who may read results and queue tests: `["<object id>"]` |
| `ALERT_EMAIL` (optional) | address for alerts |
| `AUTO_APPLY_ON_MAIN` (optional) | `true` applies after each merge |

| Secret | Value |
| --- | --- |
| `AUTHORIZED_REQUESTERS` | who may ask for what, as JSON. It is not a credential, but it lists people's addresses, and secrets are masked in logs |

**Environment `poc`** (Settings > Environments):

- **Required reviewers:** add yourself. This is the approval step.
- **Deployment branches:** limit to `main`.

On private repositories, GitHub Free, Pro and Team do not offer required reviewers, and
Free does not offer branch limits
([details](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments)).
Without them, the gates are the manual start and the typed confirmation, and anyone who can
push to the repository can reach the deploy identity. Keep write access to yourself in that case.

Also protect `main` with a rule that requires a pull request, if your plan allows it. Keep
the repository private: plan summaries show resource names and IDs.

---

## Phase 9: Deploy from VS Code on Windows

Run everything in the VS Code terminal with **PowerShell 7** (`pwsh`), not Windows PowerShell 5.1.

### 1. Install the tools

```powershell
winget install --exact --id Microsoft.PowerShell
winget install --exact --id Microsoft.VisualStudioCode
winget install --exact --id Git.Git
winget install --exact --id GitHub.cli
winget install --exact --id Microsoft.AzureCLI
winget install --exact --id Hashicorp.Terraform
winget install --exact --id Python.Python.3.13
```

Restart VS Code, press <kbd>Ctrl</kbd>+<kbd>`</kbd> and choose `pwsh` in the terminal list.

### 2. Open the project and sign in

```powershell
cd C:\path\to\entra-agentic-ai-poc
code .

az login
az account set --subscription "<subscription name or ID>"
az account show --output table
gh auth login

# Allow local scripts in this window only
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

If you downloaded the ZIP, also run `Get-ChildItem -Recurse | Unblock-File`.

### 3. Check model availability

Run the two commands in [Phase 2](#phase-2-azure-prerequisites) and edit
`terraform/poc.auto.tfvars` if needed.

### 4. Create the state storage

```powershell
./scripts/bootstrap-backend.ps1 -Location eastus2
```

Note the `TF_STATE_STORAGE_ACCOUNT` it prints.

### 5. Push the repository to GitHub

```powershell
git init -b main
git add .
git status        # terraform.tfvars and local.settings.json must not be listed
git commit -m "Entra ID agentic AI validation POC"
gh repo create entra-agentic-ai-poc --private --source . --remote origin --push
```

The first push starts "Function App deploy". It runs the tests and skips the deployment,
which is correct at this point.

### 6. Set up OIDC

```powershell
$repo = gh repo view --json nameWithOwner --jq .nameWithOwner
./scripts/setup-github-oidc.ps1 -Repository $repo -StateStorageAccount "<TF_STATE_STORAGE_ACCOUNT>"
```

Then set the environment rules from [Phase 8](#phase-8-github-variables-and-permissions).

### 7. Say who may ask for validations

An empty list denies everyone. Use group display names or object IDs, or `["*"]` for all groups.

```powershell
@'
{
  "your.address@gmail.com": { "allowed_groups": ["SG-Finance-Readers"] }
}
'@ | gh secret set AUTHORIZED_REQUESTERS

# Optional: lets you run the test in Phase 12
$me = az ad signed-in-user show --query id --output tsv
"[`"$me`"]" | gh variable set OPERATOR_OBJECT_IDS
```

### 8. Deploy

```powershell
gh workflow run terraform-plan.yml      # read the plan in the run summary
gh workflow run terraform-apply.yml -f confirm=apply
gh run watch                            # choose the run; approve it in the browser if asked
gh workflow run function-deploy.yml     # after the apply has finished
```

### 9. Finish

Continue with [Phase 12](#phase-12-gmail-setup-and-verification): Graph permissions, a test
without Gmail, and then Gmail.

---

## Phase 10: Terraform validation commands

These need no Azure access:

```powershell
cd terraform
terraform fmt -check -recursive
terraform init "-backend=false"
terraform validate
terraform test          # plans and applies everything against mocked providers
```

A local plan against the real state needs the roles of an Owner and `az login`:

```powershell
$env:ARM_SUBSCRIPTION_ID = az account show --query id --output tsv
Copy-Item terraform.tfvars.example terraform.tfvars   # then edit it to match the GitHub values

terraform init -reconfigure `
  "-backend-config=resource_group_name=rg-terraform-state" `
  "-backend-config=storage_account_name=<TF_STATE_STORAGE_ACCOUNT>" `
  "-backend-config=container_name=tfstate" `
  "-backend-config=key=entra-agentic-poc.tfstate"
terraform plan
```

Use local runs to look, and the workflow to apply.

Python checks:

```powershell
cd function-app
py -3.13 -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -r requirements-dev.txt
ruff check .
ruff format --check .
python -m pytest -q
```

After changing provider versions, refresh the checksums for Windows and for GitHub's runners:

```powershell
terraform init -upgrade "-backend=false"
terraform providers lock "-platform=windows_amd64" "-platform=linux_amd64"
```

---

## Phase 11: Running the workflows

**Every later change:**

1. Create a branch, commit, push and open a pull request.
2. "Terraform plan" runs. Read the plan in the run's **Summary**.
3. Merge.
4. **Actions > Terraform apply > Run workflow**, branch `main`, type `apply`.
5. Approve the deployment when GitHub asks. Cancel if the plan is not what you expected.

Changes in `function-app/` deploy on merge. With a required reviewer they wait for approval.

**Order matters once:** apply first, function deployment second.

**To remove everything:** delete the Gmail connection that you created by hand, then run
`terraform destroy` locally. Terraform stops if the resource group still holds resources it
does not manage, such as an action group that Application Insights added. Delete those
first. The Key Vault stays recoverable for its retention period, and a new deployment
recovers it. Afterwards, delete the two app registrations and remove the lock before you
delete `rg-terraform-state`.

---

## Phase 12: Gmail setup and verification

### A. Grant the Graph permissions (administrator, once)

Take `function_identity_principal_id` and `storage_account_name` from the apply summary.

```powershell
./scripts/grant-graph-permissions.ps1 -PrincipalId "<function_identity_principal_id>"
```

This grants `User.Read.All` and `GroupMember.Read.All`, both read-only. They cover the
whole directory, because Graph application permissions cannot be limited to some groups.
The allow-list does that limiting in code. A managed identity caches its token, so
new permissions can take some hours to work. Restarting the Function App may help.

### B. Test the agents without Gmail

This needs your ID in `OPERATOR_OBJECT_IDS` and your address in `AUTHORIZED_REQUESTERS`:

```powershell
./scripts/test-pipeline.ps1 -StorageAccount "<storage_account_name>" `
  -Sender "your.address@gmail.com" `
  -Question "Is alice@contoso.com a member of SG-Finance-Readers?"
```

Then check that authorization works:

| Test | Expected outcome |
| --- | --- |
| Allowed sender, allowed group | `member` or `not_member` |
| Allowed sender, other group | `denied`, reason `group_not_allowed` |
| Unknown sender | `denied`, reason `unknown_sender`, notify `False` |
| "Add bob@contoso.com to SG-Finance-Readers" | `unsupported` |

### C. Connect Gmail (by hand, once)

**An `@gmail.com` account needs your own Google OAuth app.** With Microsoft's shared app,
Google blocks workflows that combine consumer Gmail with connectors such as HTTP
([Microsoft's explanation](https://learn.microsoft.com/azure/connectors/connectors-google-data-security-privacy-policy)).
Google Workspace accounts are not restricted, but the steps below work for them too.

1. Open the [Google setup page](https://console.developers.google.com/start/api?id=gmail&credential=client_key),
   create a project and enable the **Gmail API**.
2. Configure the consent screen: **External**, scope `https://mail.google.com/`, authorized
   domain `azure-apim.net`. Add your address as a test user.
3. Create an **OAuth client ID** of type **Web application** with this redirect URI:
   `https://global.consent.azure-apim.net/redirect`
4. Copy the client ID and secret. Do not put them in the repository or in GitHub.
5. Set the app's publishing status to **In production**. In **Testing**, Google ends the
   sign-in after 7 days and the workflow stops. For your own use you can continue past the
   "unverified app" warning.
6. In the Azure portal, open `logic-gmail-entra-poc` > **Logic app designer**. Select the
   Gmail trigger > **Change connection** > **Add new**.
7. Choose **Bring your own application**, enter the client ID and secret, select
   **Sign in** and allow access with the mailbox that receives the requests.
8. Close the designer **without saving**. Terraform owns the workflow, and the new
   connection exists already.
9. Find its name. It is the one that is not `gmail-placeholder`:

   ```powershell
   az resource list --resource-group rg-entra-agentic-poc `
     --resource-type Microsoft.Web/connections --query "[].name" --output tsv
   ```

10. Put it in `terraform/poc.auto.tfvars`, merge the change and run **Terraform apply**:

    ```hcl
    gmail_connection_name = "gmail-1"
    logic_app_enabled     = true
    ```

### D. Test the whole path

Send an email to the mailbox from an address on the allow-list:

> **Subject:** ENTRA-VALIDATE group check
> **Body:** Is alice@contoso.com a member of SG-Finance-Readers?

The answer should arrive within about 5 minutes. Look at **Runs history** in the Logic App.
Inputs and outputs are hidden there on purpose, because they hold email content.

### E. Check the security settings

```powershell
$rg = "rg-entra-agentic-poc"
$storage = az storage account list --resource-group $rg --query "[0].name" --output tsv
az storage account show --name $storage --query "{sharedKey:allowSharedKeyAccess, tls:minimumTlsVersion, https:enableHttpsTrafficOnly}"
az cognitiveservices account list --resource-group $rg --query "[].{name:name, keysDisabled:properties.disableLocalAuth}"
```

Expect `sharedKey: false`, `TLS1_2`, `https: true` and `keysDisabled: true`.

### F. Monitoring

Every agent writes one JSON line per event with a correlation ID. Only a fixed list of
fields can be logged, and the unit tests check that names, addresses and answers never
appear. Run these in the Log Analytics workspace:

```kusto
// Everything about one request
AppTraces
| where Message startswith '{"event"'
| extend e = parse_json(Message)
| where e.correlation_id == "<gmail message id>"
| project TimeGenerated, e.event, e.agent, e.intent, e.reason, e.error_type, e.status_code
| order by TimeGenerated asc

// Events per hour: NLP, queue processing, orchestrator, denials, errors
AppTraces
| where Message startswith '{"event"'
| extend event = tostring(parse_json(Message).event)
| summarize count() by event, bin(TimeGenerated, 1h)
```

| Event | Meaning |
| --- | --- |
| `agent_started`, `agent_finished` | a queue message was picked up or done, with duration |
| `intent_extracted` | the NLP agent finished |
| `authorization_granted`, `authorization_denied` | the decision, with a reason if denied |
| `validation_completed` | Graph answered |
| `api_error` | a call to OpenAI, Graph or Storage failed, will be retried |
| `workflow_failed` | all 5 attempts failed, the message is in a `-poison` queue |
| `duplicate_skipped` | the message was handled before |

Set `ALERT_EMAIL` to get alerts for denials, API errors and failures.

---

## Phase 13: Troubleshooting

### GitHub and sign-in

| Message | Cause and fix |
| --- | --- |
| `AADSTS70021` or `AADSTS700213: No matching federated identity record` | The error shows the subject that GitHub sent. Compare it with the federated credential. Usual causes: old or new subject format (`-SubjectFormat`), another environment name, or a run that is not on `main` |
| `Login failed ... client-id ... not supplied` | The repository variables are missing. Run the OIDC script again |
| The "Apply" job is skipped | You did not type exactly `apply`, or the branch is not `main` |
| `Unable to get ACTIONS_ID_TOKEN_REQUEST_URL` | `id-token: write` is missing, or the pull request is from a fork |

### Terraform

| Message | Cause and fix |
| --- | --- |
| `403 AuthorizationPermissionMismatch` during init | The role on the state container is missing or a few minutes old. Wait, then check it |
| `Failed to get existing workspaces` or `404` | Wrong backend values, or the bootstrap script has not run |
| `Error acquiring the state lock` | Another run is active. If one crashed, run `terraform force-unlock <lock id>` locally |
| `AuthorizationFailed ... roleAssignments/write` | `rbac.tf` uses a role that is not in `$AssignableRoles`. Add it and run the OIDC script again |
| `InsufficientQuota` | Lower `openai_deployment_capacity` or request quota |
| `DeploymentModelNotSupported` | The model, version or SKU is not offered in this region. See Phase 2 |
| `FlagMustBeSetForRestore` on the OpenAI account | A deleted account has the same name. Purge it with `az cognitiveservices account purge` |
| `MissingSubscriptionRegistration` | Run the bootstrap script again. It registers the providers |
| `StorageAccountAlreadyTaken` | Set `name_suffix_salt` before the first successful apply |
| `Provider dependency changes detected` | Commit an updated `.terraform.lock.hcl` (Phase 10) |

### Function App

| Problem | Cause and fix |
| --- | --- |
| "The functions did not register" | Open the Function App > **Log stream**. An import error or a missing setting appears there |
| Messages stay in the queue | Check the role assignments and the three `AzureWebJobsStorage__*` settings. New roles can take up to 10 minutes |
| `status_code: 403`, agent `orchestrator` | The Graph permissions are missing or the token is older than the grant (Phase 12 A) |
| `status_code: 401` or `403`, agent `nlp` | The role "Cognitive Services OpenAI User" is missing or new |
| `status_code: 404`, agent `nlp` | The deployment name does not match `AZURE_OPENAI_DEPLOYMENT` |
| `status_code: 429`, agent `nlp` | Raise `openai_deployment_capacity` |
| Every request is denied | `AUTHORIZED_REQUESTERS` is empty or has another address. Run apply after you change the secret |
| Always `unsupported` | The user name or group is not written out in the email, or the email asks several things. Long HTML emails are cut after 12,000 characters, so send plain text |
| Messages in a `-poison` queue | Find `workflow_failed` in the logs, fix the cause, and send the email again |

### Logic App and Gmail

| Problem | Cause and fix |
| --- | --- |
| Gmail is "not compliant" with the other connectors | You used the shared Google app with a consumer account. Use your own (Phase 12 C) |
| `redirect_uri_mismatch` | The redirect URI in the Google client is not exactly the one above |
| The connection stops after 7 days | The Google app is still in **Testing** |
| The trigger never fires | The workflow is disabled, the subject lacks the filter text, or the mail is not in the inbox |
| `403` when it writes to the queue | The role is new. Wait 10 minutes and resubmit the run |
| The run fails with `ReportTimeout` | The agents did not finish. Search the logs for the message ID |
| An apply reverts a change made in the designer | This is intended. Change `logic-app/workflow.json` instead |

---

## Before production

- Replace email as the way in with a channel where people sign in to Entra ID.
- Turn on `enable_private_networking`, and use self-hosted runners in the VNet if you close
  the public endpoints completely.
- Use a separate subscription, state file and GitHub environment per stage.
- Use ZRS storage, 90-day vault retention and alerts to an on-call address.
- Limit who can see the plan summaries, the state container and the poison queues.
