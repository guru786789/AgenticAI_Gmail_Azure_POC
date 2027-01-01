<#
.SYNOPSIS
  Gives the Function App's managed identity read-only Microsoft Graph access.

.DESCRIPTION
  Run once after the first "Terraform apply", signed in as a Privileged Role
  Administrator or Global Administrator. Terraform does not do this, because the
  pipeline would then need the power to grant itself any Graph permission.

  User.Read.All         find the user by user principal name
  GroupMember.Read.All  find the group and check membership

.EXAMPLE
  ./scripts/grant-graph-permissions.ps1 -PrincipalId <function_identity_principal_id output>

.EXAMPLE
  ./scripts/grant-graph-permissions.ps1 -PrincipalId <id> -Remove
#>
#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [guid] $PrincipalId,
    [switch] $Remove
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$permissions = 'User.Read.All', 'GroupMember.Read.All'
$graphAppId = '00000003-0000-0000-c000-000000000000' # Microsoft Graph, the same in every tenant
$assignmentsUrl = "https://graph.microsoft.com/v1.0/servicePrincipals/$PrincipalId/appRoleAssignments"

function Invoke-Az {
    $output = & az @args
    if ($LASTEXITCODE -ne 0) { throw "az $($args[0..1] -join ' ') failed. See the message above." }
    return $output
}

$graph = Invoke-Az ad sp show --id $graphAppId --output json | ConvertFrom-Json
$current = @((Invoke-Az rest --method get --url $assignmentsUrl | ConvertFrom-Json).value)

foreach ($permission in $permissions) {
    $role = $graph.appRoles | Where-Object { $_.value -eq $permission -and $_.allowedMemberTypes -contains 'Application' }
    $assignment = $current | Where-Object { $_.appRoleId -eq $role.id -and $_.resourceId -eq $graph.id }

    if ($Remove) {
        if ($assignment) { Invoke-Az rest --method delete --url "$assignmentsUrl/$($assignment.id)" | Out-Null }
        Write-Host "Removed: $permission"
    }
    elseif ($assignment) {
        Write-Host "Already granted: $permission"
    }
    else {
        $file = New-TemporaryFile
        try {
            @{ principalId = "$PrincipalId"; resourceId = $graph.id; appRoleId = $role.id } |
                ConvertTo-Json | Set-Content -Path $file -Encoding ascii
            Invoke-Az rest --method post --url $assignmentsUrl --body "@$file" | Out-Null
        }
        finally { Remove-Item $file -Force }
        Write-Host "Granted: $permission"
    }
}
