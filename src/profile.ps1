# Azure Functions PowerShell worker profile — runs once per cold start, before any function invocation.
# Dot-sources the shared GraphCore helpers so every function in this app can call
# Get-GraphToken / Invoke-GraphRequest / ConvertTo-AgentResponse without re-importing per function.

$graphCorePath = Join-Path $PSScriptRoot 'modules/GraphCore'
Get-ChildItem -Path $graphCorePath -Filter '*.ps1' | ForEach-Object {
    . $_.FullName
}
