<#
.SYNOPSIS
  Creates the two Entra identities that GitHub Actions uses, without secrets.

.DESCRIPTION
  gh-entra-agentic-plan    Reads Azure and the state. Trusted from pull requests and from main.
  gh-entra-agentic-deploy  Deploys. Trusted only from the GitHub environment (default "poc").

  A pull request can change a workflow file, so pull requests must never reach an
  identity that can write. That is why there are two.

  With the GitHub CLI signed in ("gh auth login"), the script also creates the
  environment and sets the repository variables. It is safe to run again.

  Needs: "az login" as Owner (or User Access Administrator) of the subscription,
  plus the right to register applications in Entra ID.

.EXAMPLE
  ./scripts/setup-github-oidc.ps1 -Repository my-user/entra-agentic-ai-poc -StateStorageAccount stterraformstate1a2b3c
#>
#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[^/\s]+/[^/\s]+$')] [string] $Repository,
    [Parameter(Mandatory)] [string] $StateStorageAccount,
    [string] $StateResourceGroup = 'rg-terraform-state',
    [string] $StateContainer = 'tfstate',
    [string] $StateKey = 'entra-agentic-poc.tfstate',
    [string] $Environment = 'poc',

    # Repositories created after July 15, 2026 send a subject that contains numeric
    # IDs (Immutable). Use Legacy for an older repository that was not switched over.
    [ValidateSet('Immutable', 'Legacy')] [string] $SubjectFormat = 'Immutable',

    # Needed only for the Immutable format when the GitHub CLI is not available.
    [string] $OwnerId = '',
    [string] $RepositoryId = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The only roles the pipeline may hand out. Keep in step with terraform/rbac.tf.
$AssignableRoles = @(
    'Storage Blob Data Owner'
    'Storage Queue Data Contributor'
    'Storage Queue Data Message Sender'
    'Storage Table Data Contributor'
    'Storage Table Data Reader'
    'Cognitive Services OpenAI User'
    'Key Vault Secrets User'
    'Monitoring Metrics Publisher'
)

function Invoke-Az {
    $output = & az @args
    if ($LASTEXITCODE -ne 0) { throw "az $($args[0..1] -join ' ') failed. See the message above." }
    return $output
}

function Invoke-AzWithBody {
    # Passes JSON through a file. Quoting JSON on a Windows command line is fragile.
    param([hashtable] $Body, [string[]] $Arguments, [string] $BodyOption)
    $file = New-TemporaryFile
    try {
        $Body | ConvertTo-Json -Depth 10 | Set-Content -Path $file -Encoding ascii
        Invoke-Az @Arguments $BodyOption "@$file" --output none
    }
    finally { Remove-Item $file -Force }
}

function Get-OrCreateIdentity([string] $Name) {
    $found = @(Invoke-Az ad app list --display-name $Name --output json | ConvertFrom-Json | Where-Object displayName -eq $Name)
    if ($found.Count -gt 1) { throw "More than one application is named $Name." }
    $app = if ($found) { $found[0] } else {
        Invoke-Az ad app create --display-name $Name --sign-in-audience AzureADMyOrg --output json | ConvertFrom-Json
    }
    $servicePrincipal = @(Invoke-Az ad sp list --filter "appId eq '$($app.appId)'" --output json | ConvertFrom-Json)
    if (-not $servicePrincipal) {
        $servicePrincipal = @(Invoke-Az ad sp create --id $app.appId --output json | ConvertFrom-Json)
    }
    return [pscustomobject]@{ Name = $Name; AppId = $app.appId; PrincipalId = $servicePrincipal[0].id }
}

function Set-FederatedCredential($Identity, [string] $Name, [string] $Subject) {
    $existing = @(Invoke-Az ad app federated-credential list --id $Identity.AppId --output json | ConvertFrom-Json | Where-Object name -eq $Name)
    $body = @{
        name      = $Name
        issuer    = 'https://token.actions.githubusercontent.com'
        subject   = $Subject
        audiences = @('api://AzureADTokenExchange')
    }
    if ($existing) {
        Invoke-AzWithBody -Body $body -BodyOption '--parameters' -Arguments @(
            'ad', 'app', 'federated-credential', 'update', '--id', $Identity.AppId, '--federated-credential-id', $existing[0].id)
    }
    else {
        Invoke-AzWithBody -Body $body -BodyOption '--parameters' -Arguments @(
            'ad', 'app', 'federated-credential', 'create', '--id', $Identity.AppId)
    }
    Write-Host "  $($Identity.Name) trusts $Subject"
}

function Grant-Role($Identity, [string] $Role, [string] $Scope, [string] $Condition = '') {
    $roleId = Get-RoleId $Role
    # A stable name makes the request repeatable.
    $md5 = [System.Security.Cryptography.MD5]::Create()
    $seed = [System.Text.Encoding]::UTF8.GetBytes("$Scope|$roleId|$($Identity.PrincipalId)")
    $assignmentName = [guid]::new($md5.ComputeHash($seed)).ToString()
    $properties = @{
        roleDefinitionId = "/subscriptions/$subscriptionId/providers/Microsoft.Authorization/roleDefinitions/$roleId"
        principalId      = $Identity.PrincipalId
        principalType    = 'ServicePrincipal'
    }
    if ($Condition) {
        $properties.condition = $Condition
        $properties.conditionVersion = '2.0'
    }
    Invoke-AzWithBody -Body @{ properties = $properties } -BodyOption '--body' -Arguments @(
        'rest', '--method', 'put', '--url',
        "https://management.azure.com$Scope/providers/Microsoft.Authorization/roleAssignments/${assignmentName}?api-version=2022-04-01")
    Write-Host "  $($Identity.Name): $Role"
}

function Get-RoleId([string] $Role) {
    $definition = @(Invoke-Az role definition list --name $Role --output json | ConvertFrom-Json)
    if (-not $definition) { throw "Role '$Role' was not found." }
    return $definition[0].name
}

$account = Invoke-Az account show --output json | ConvertFrom-Json
$subscriptionId = $account.id
$subscriptionScope = "/subscriptions/$subscriptionId"
$containerScope = "$subscriptionScope/resourceGroups/$StateResourceGroup/providers/Microsoft.Storage/storageAccounts/$StateStorageAccount/blobServices/default/containers/$StateContainer"

$useGh = $false
if (Get-Command gh -ErrorAction SilentlyContinue) {
    & gh auth status 2>&1 | Out-Null
    $useGh = $LASTEXITCODE -eq 0
}

# --- Subject prefix -----------------------------------------------------------
$owner, $repo = $Repository -split '/'
if ($SubjectFormat -eq 'Immutable') {
    if (-not ($OwnerId -and $RepositoryId)) {
        if (-not $useGh) { throw 'Sign in with "gh auth login", or pass -OwnerId and -RepositoryId.' }
        $info = & gh api "repos/$Repository" | ConvertFrom-Json
        if ($LASTEXITCODE -ne 0) { throw "Cannot read $Repository. Push the repository to GitHub first." }
        $owner, $repo = $info.full_name -split '/'
        $OwnerId = $info.owner.id
        $RepositoryId = $info.id
    }
    $prefix = "repo:$owner@$OwnerId/$repo@$RepositoryId"
}
else {
    $prefix = "repo:$owner/$repo"
}

# --- Identities and trust -----------------------------------------------------
Write-Host 'Identities and trusted GitHub subjects:'
$plan = Get-OrCreateIdentity 'gh-entra-agentic-plan'
$deploy = Get-OrCreateIdentity 'gh-entra-agentic-deploy'
Set-FederatedCredential $plan 'github-pull-request' "${prefix}:pull_request"
Set-FederatedCredential $plan 'github-main' "${prefix}:ref:refs/heads/main"
Set-FederatedCredential $deploy "github-environment-$Environment" "${prefix}:environment:$Environment"

# --- Roles ----------------------------------------------------------------------
Write-Host 'Roles:'
Grant-Role $plan 'Reader' $subscriptionScope
Grant-Role $plan 'Storage Blob Data Reader' $containerScope
Grant-Role $deploy 'Contributor' $subscriptionScope
Grant-Role $deploy 'Storage Blob Data Contributor' $containerScope

# Terraform creates role assignments, which Contributor cannot do. This role can,
# and the condition limits it to the list above. It cannot grant Owner, for example.
$guids = ($AssignableRoles | ForEach-Object { Get-RoleId $_ }) -join ', '
$condition = "((!(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})) OR " +
    "(@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {$guids})) AND " +
    "((!(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})) OR " +
    "(@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {$guids}))"
Grant-Role $deploy 'Role Based Access Control Administrator' $subscriptionScope $condition

# --- GitHub -----------------------------------------------------------------------
$variables = [ordered]@{
    AZURE_CLIENT_ID          = $deploy.AppId
    AZURE_PLAN_CLIENT_ID     = $plan.AppId
    AZURE_TENANT_ID          = $account.tenantId
    AZURE_SUBSCRIPTION_ID    = $subscriptionId
    TF_STATE_RESOURCE_GROUP  = $StateResourceGroup
    TF_STATE_STORAGE_ACCOUNT = $StateStorageAccount
    TF_STATE_CONTAINER       = $StateContainer
    TF_STATE_KEY             = $StateKey
}

if ($useGh) {
    Write-Host "Setting variables in $Repository ..."
    foreach ($name in $variables.Keys) {
        & gh variable set $name --repo $Repository --body $variables[$name]
        if ($LASTEXITCODE -ne 0) { throw "Could not set the GitHub variable $name." }
    }
    & gh api --method PUT "repos/$Repository/environments/$Environment" --silent
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Could not create the environment '$Environment'. Create it by hand (README, Phase 8)."
    }
}
else {
    Write-Host 'GitHub CLI not signed in. Add these repository variables by hand:'
}
foreach ($name in $variables.Keys) { Write-Host "  $name = $($variables[$name])" }

Write-Host "Next: open the environment '$Environment' in the GitHub settings, add yourself as a required reviewer and limit it to main." -ForegroundColor Green
