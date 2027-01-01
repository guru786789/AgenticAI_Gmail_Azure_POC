<#
.SYNOPSIS
  Tests the agents without Gmail: puts a request on the first queue and waits for the report.

.DESCRIPTION
  Your object ID must be in OPERATOR_OBJECT_IDS (README, Phase 8), and the sender
  must be in AUTHORIZED_REQUESTERS unless you want to see a denial.

.EXAMPLE
  ./scripts/test-pipeline.ps1 -StorageAccount stentraagentic1a2b3c -Sender me@example.com `
      -Question 'Is alice@contoso.com a member of SG-Finance-Readers?'
#>
#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $StorageAccount,
    [Parameter(Mandatory)] [string] $Sender,
    [Parameter(Mandatory)] [string] $Question,
    [int] $TimeoutSeconds = 240
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$messageId = 'test-' + [guid]::NewGuid().ToString('N')
$json = [ordered]@{
    message_id    = $messageId
    sender        = $Sender
    subject       = 'ENTRA-VALIDATE test'
    body          = $Question
    received_time = (Get-Date).ToUniversalTime().ToString('o')
} | ConvertTo-Json -Compress
$content = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($json))

& az storage message put --account-name $StorageAccount --queue-name gmail-nlp-requests `
    --content $content --time-to-live 3600 --auth-mode login --output none
if ($LASTEXITCODE -ne 0) { throw 'Could not add the message. Is your object ID in OPERATOR_OBJECT_IDS?' }
Write-Host "Queued. Correlation ID: $messageId"

$deadline = (Get-Date).AddSeconds($TimeoutSeconds)
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 10
    $row = & az storage entity show --account-name $StorageAccount --table-name ValidationResults `
        --partition-key report --row-key $messageId --auth-mode login --output json 2>$null
    if ($LASTEXITCODE -eq 0 -and $row) {
        $report = $row | ConvertFrom-Json
        Write-Host "Outcome:  $($report.outcome)" -ForegroundColor Green
        Write-Host "Reason:   $($report.reason)"
        Write-Host "Notify:   $($report.notify) $($report.recipient)"
        return
    }
    Write-Host '  waiting for the report...'
}
throw "No report after $TimeoutSeconds seconds. Search Application Insights for $messageId."
