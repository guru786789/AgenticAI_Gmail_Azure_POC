<#
.SYNOPSIS
  Creates the Azure Blob Storage backend for Terraform state. Run it once.

.DESCRIPTION
  Terraform cannot create the place where it keeps its own state, so this must
  run before the first "terraform init". It is safe to run again.

  Needs: Azure CLI, "az login", and Owner (or Contributor plus User Access
  Administrator) on the subscription.

.EXAMPLE
  ./scripts/bootstrap-backend.ps1 -Location eastus2
#>
#Requires -Version 7.2
[CmdletBinding()]
param(
    [string] $Location = 'eastus2',
    [string] $ResourceGroup = 'rg-terraform-state',
    [string] $StorageAccount = '',
    [string] $Container = 'tfstate',
    [string] $StateKey = 'entra-agentic-poc.tfstate',
    [ValidateSet('Standard_LRS', 'Standard_ZRS', 'Standard_GRS')]
    [string] $Sku = 'Standard_ZRS'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-Az {
    # Runs the Azure CLI and stops the script when a command fails.
    $output = & az @args
    if ($LASTEXITCODE -ne 0) { throw "az $($args[0..1] -join ' ') failed. See the message above." }
    return $output
}

$subscription = Invoke-Az account show --output json | ConvertFrom-Json
Write-Host "Subscription: $($subscription.name) ($($subscription.id))"

if (-not $StorageAccount) {
    # Derived from the subscription ID, so a second run finds the same account.
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $hash = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($subscription.id))
    $StorageAccount = 'stterraformstate' + (-join ($hash[0..2] | ForEach-Object { $_.ToString('x2') }))
}

Write-Host 'Registering resource providers (the first time can take a few minutes)...'
$providers = @(
    'Microsoft.AlertsManagement', 'Microsoft.App', 'Microsoft.CognitiveServices', 'Microsoft.Insights',
    'Microsoft.KeyVault', 'Microsoft.Logic', 'Microsoft.ManagedIdentity', 'Microsoft.Network',
    'Microsoft.OperationalInsights', 'Microsoft.Storage', 'Microsoft.Web'
)
foreach ($provider in $providers) {
    Invoke-Az provider register --namespace $provider --wait --output none
}

Write-Host "Creating $ResourceGroup / $StorageAccount ..."
Invoke-Az group create --name $ResourceGroup --location $Location --output none
Invoke-Az storage account create `
    --name $StorageAccount --resource-group $ResourceGroup --location $Location `
    --kind StorageV2 --sku $Sku `
    --https-only true --min-tls-version TLS1_2 `
    --allow-blob-public-access false --allow-shared-key-access false `
    --output none

# State holds sensitive values. Versioning and soft delete allow recovery.
Invoke-Az storage account blob-service-properties update `
    --account-name $StorageAccount --resource-group $ResourceGroup `
    --enable-versioning true `
    --enable-delete-retention true --delete-retention-days 30 `
    --enable-container-delete-retention true --container-delete-retention-days 30 `
    --output none
Invoke-Az storage container-rm create `
    --name $Container --storage-account $StorageAccount --resource-group $ResourceGroup --output none
Invoke-Az lock create `
    --name do-not-delete-terraform-state --lock-type CanNotDelete `
    --resource-group $ResourceGroup --resource-name $StorageAccount `
    --resource-type Microsoft.Storage/storageAccounts --output none

# Lets you run Terraform locally with your own sign-in.
$accountId = "/subscriptions/$($subscription.id)/resourceGroups/$ResourceGroup/providers/Microsoft.Storage/storageAccounts/$StorageAccount"
$containerId = "$accountId/blobServices/default/containers/$Container"
$userId = Invoke-Az ad signed-in-user show --query id --output tsv
Invoke-Az role assignment create `
    --assignee-object-id $userId --assignee-principal-type User `
    --role 'Storage Blob Data Contributor' --scope $containerId --output none

# An empty state lets the read-only plan identity run before the first apply.
Write-Host 'Creating the empty state file (a new role can take a few minutes to work)...'
$stateFile = New-TemporaryFile
try {
    @{ version = 4; terraform_version = '1.17.3'; serial = 0; lineage = [guid]::NewGuid().ToString(); outputs = @{}; resources = @() } |
        ConvertTo-Json | Set-Content -Path $stateFile -Encoding ascii

    $ready = $false
    foreach ($attempt in 1..20) {
        $exists = & az storage blob exists --account-name $StorageAccount --container-name $Container `
            --name $StateKey --auth-mode login --query exists --output tsv 2>$null
        if ($LASTEXITCODE -eq 0) {
            if ($exists -eq 'true') { $ready = $true; break }
            & az storage blob upload --account-name $StorageAccount --container-name $Container `
                --name $StateKey --file $stateFile --auth-mode login --output none 2>$null
            if ($LASTEXITCODE -eq 0) { $ready = $true; break }
        }
        Write-Host "  waiting for the role assignment ($attempt/20)"
        Start-Sleep -Seconds 15
    }
    if (-not $ready) { throw 'No access to the state container yet. Wait a few minutes and run this script again.' }
}
finally {
    Remove-Item $stateFile -Force
}

Write-Host "`nThe backend is ready. You need these values next:" -ForegroundColor Green
Write-Host "  TF_STATE_RESOURCE_GROUP  = $ResourceGroup"
Write-Host "  TF_STATE_STORAGE_ACCOUNT = $StorageAccount"
Write-Host "  TF_STATE_CONTAINER       = $Container"
Write-Host "  TF_STATE_KEY             = $StateKey"
