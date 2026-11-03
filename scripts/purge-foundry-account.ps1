#Requires -Version 7.4
<#
.SYNOPSIS
    Permanently purges one soft-deleted Foundry (Cognitive Services) account.
.DESCRIPTION
    Run after az login. This is irreversible: the deleted account and its data
    cannot be restored after purging. Requires permission to purge Cognitive
    Services accounts. Does not delete active accounts or the resource group.
.EXAMPLE
    ./scripts/purge-foundry-account.ps1 -SubscriptionId "<subscription-id>" -ResourceGroupName "rg-intuneassistant-test" -AccountName "aif-intuneassistant-test-3i2jzr" -Location "westeurope" -WhatIf
.EXAMPLE
    ./scripts/purge-foundry-account.ps1 -SubscriptionId "<subscription-id>" -ResourceGroupName "rg-intuneassistant-test" -AccountName "aif-intuneassistant-test-3i2jzr" -Location "westeurope"
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param (
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$SubscriptionId,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ResourceGroupName,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$AccountName,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$Location
)

$ErrorActionPreference = 'Stop'
Get-Command az -ErrorAction Stop | Out-Null

$resourceId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.CognitiveServices/accounts/$AccountName"
if ($PSCmdlet.ShouldProcess("$resourceId (location: $Location)", 'Permanently purge soft-deleted account and its data')) {
    az cognitiveservices account purge `
        --subscription $SubscriptionId `
        --resource-group $ResourceGroupName `
        --name $AccountName `
        --location $Location `
        --only-show-errors

    if ($LASTEXITCODE -ne 0) {
        throw "Failed to purge soft-deleted account '$AccountName' (Azure CLI exit code: $LASTEXITCODE)."
    }

    Write-Host "Purged soft-deleted account '$AccountName'. You can retry the Bicep deployment."
}
