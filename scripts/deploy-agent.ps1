#Requires -Version 7.4
<#
.SYNOPSIS
    Creates or updates the Foundry agent (system instructions + OpenAPI tool with managed-identity
    auth) against a deployed Foundry project. Run after `az deployment sub create` for main.bicep.

.DESCRIPTION
    The agent definition itself is not an ARM/Bicep resource type today (see
    docs/ARCHITECTURE.md "Foundry agent + tool: ARM-deployable?") — it is created via the
    Foundry Agent Service REST API against the project endpoint. This script is the scripted,
    non-portal equivalent, intended to run as a step in .github/workflows/deploy.yml right
    after the Bicep deployment, authenticated with the same OIDC federated credential used
    for the infrastructure deployment (it needs Cognitive Services Contributor / Azure AI
    Developer on the Foundry project to create agents).

    This targets the current Microsoft Foundry **Agents (v1)** API — a "prompt agent"
    (definition.kind = "prompt") — not the deprecated Assistants-compatible surface
    (POST .../assistants). An earlier version of this script targeted /assistants; agents
    created that way show up in the Foundry portal under "Assistants are not yet supported /
    Update your agents" and must be recreated through the /agents API, which is what this
    script now does. Confirmed against:
      https://learn.microsoft.com/en-us/azure/foundry/agents/quickstarts/prompt-agent
      https://learn.microsoft.com/en-us/rest/api/microsoft-foundry/aiproject
      https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/tools/openapi
        (OpenAPI tool managed-identity auth: auth.type = "managed_identity", audience
        nested under auth.security_scheme.audience, not directly on auth — a first attempt
        with audience directly on auth failed with
        "Unknown parameter: 'tools[0].openapi.auth.audience'", which is how this was caught)
    as of 2026-09. Re-verify before relying on this against a future API version — Foundry's
    agent surface has changed more than once since GA.

    Behavior: POSTs to {ProjectEndpoint}/agents?api-version=v1 to create the agent (this also
    creates version 1). If the agent already exists (409), falls back to POSTing a new version
    at {ProjectEndpoint}/agents/{AgentName}/versions?api-version=v1 instead, so re-running this
    script after an instructions/tool change updates the agent rather than failing.

.PARAMETER ProjectEndpoint
    Foundry project endpoint, e.g. https://<foundryAccountName>.services.ai.azure.com/api/projects/<projectName>
    (from infra/main.bicep output foundryAccountEndpoint + foundryProjectName).

.PARAMETER FunctionAppHostName
    Default host name of the deployed Function App (from output functionAppDefaultHostName).

.PARAMETER FunctionAppAudience
    Application ID URI of the Function App's Entra app registration (from output functionAppAudience).

.PARAMETER ModelDeploymentName
    Name of the Foundry model deployment to use (from output foundryModelDeploymentName).

.PARAMETER OpenApiSpecPath
    Path to the OpenAPI spec describing the Function App's tools.
#>

param(
    [Parameter(Mandatory)]
    [string]$ProjectEndpoint,

    [Parameter(Mandatory)]
    [string]$FunctionAppHostName,

    [Parameter(Mandatory)]
    [string]$FunctionAppAudience,

    [Parameter(Mandatory)]
    [string]$ModelDeploymentName,

    [Parameter()]
    [string]$OpenApiSpecPath = (Join-Path $PSScriptRoot '../openapi/intune-tools.yaml'),

    [Parameter()]
    [string]$AgentName = 'intune-assistant',

    [Parameter()]
    [string]$ApiVersion = 'v1'
)

$ErrorActionPreference = 'Stop'

Write-Host "Acquiring token for Foundry project scope..."
$token = az account get-access-token --resource 'https://ai.azure.com' --query accessToken -o tsv
if (-not $token) {
    throw 'Failed to acquire an access token for https://ai.azure.com. Run `az login` (or ensure the CI OIDC identity is signed in) first.'
}

$headers = @{
    Authorization  = "Bearer $token"
    'Content-Type' = 'application/json'
}

Write-Host "Reading OpenAPI spec from $OpenApiSpecPath ..."
$openApiYaml = Get-Content -Raw -Path $OpenApiSpecPath
$openApiYaml = $openApiYaml -replace 'REPLACE_WITH_FUNCTION_APP_HOSTNAME', $FunctionAppHostName

# The Foundry agents API expects the OpenAPI document as a JSON object for the tool
# definition; convert YAML -> JSON with a minimal parser call (ConvertFrom-Yaml is not a
# built-in cmdlet — PowerShell 7.4 has no native YAML support). This repo intentionally
# avoids third-party module dependencies (see C1's spirit for the app itself), so document
# the manual step: use the Bicep/Functions Core Tools environment's Python (pyyaml) or a
# `yq` binary in CI to do the conversion before invoking this script, or maintain a JSON
# mirror of openapi/intune-tools.yaml. CI workflow below uses `yq`.
if (-not (Get-Command yq -ErrorAction SilentlyContinue)) {
    throw "yq is required to convert the OpenAPI YAML spec to JSON for the Foundry agents API. Install it (see .github/workflows/deploy.yml, or `brew install yq` locally) or provide a pre-converted JSON file."
}
$openApiJsonPath = [System.IO.Path]::GetTempFileName()
Set-Content -Path $openApiJsonPath -Value $openApiYaml
$openApiJson = (yq -o=json $openApiJsonPath) | ConvertFrom-Json -Depth 50
Remove-Item $openApiJsonPath -Force

$openApiTool = @{
    type    = 'openapi'
    openapi = @{
        name        = 'intune_assistant_api'
        description = 'Read-only Microsoft Intune data (devices, policies, apps, conflicts) via Microsoft Graph.'
        spec        = $openApiJson
        auth        = @{
            type            = 'managed_identity'
            security_scheme = @{
                audience = $FunctionAppAudience
            }
        }
    }
}

$instructions = Get-Content -Raw -Path (Join-Path $PSScriptRoot '../docs/agent-instructions.txt')
$description = 'Read-only Microsoft Intune assistant: devices, policies, apps, and conflict detection via Microsoft Graph.'

$definition = @{
    kind         = 'prompt'
    model        = $ModelDeploymentName
    instructions = $instructions
    tools        = @($openApiTool)
}

$createAgentBody = @{
    name        = $AgentName
    description = $description
    definition  = $definition
} | ConvertTo-Json -Depth 50

$createAgentUri = "$ProjectEndpoint/agents?api-version=$ApiVersion"

Write-Host "Creating agent '$AgentName' at $createAgentUri ..."
try {
    $result = Invoke-RestMethod -Uri $createAgentUri -Method Post -Headers $headers -Body $createAgentBody -ErrorAction Stop
    Write-Host "Agent created: id=$($result.id) name=$($result.name)"
    $result | ConvertTo-Json -Depth 10
    return
}
catch {
    $statusCode = $null
    if ($_.Exception.Response) {
        $statusCode = [int]$_.Exception.Response.StatusCode
    }
    if ($statusCode -ne 409) {
        throw "Agent creation failed: $($_.Exception.Message). Response: $($_.ErrorDetails.Message)"
    }
    Write-Host "Agent '$AgentName' already exists (409) — creating a new version instead."
}

$createVersionBody = @{
    description = $description
    definition  = $definition
} | ConvertTo-Json -Depth 50

$createVersionUri = "$ProjectEndpoint/agents/$AgentName/versions?api-version=$ApiVersion"

Write-Host "Creating new version of agent '$AgentName' at $createVersionUri ..."
try {
    $result = Invoke-RestMethod -Uri $createVersionUri -Method Post -Headers $headers -Body $createVersionBody -ErrorAction Stop
}
catch {
    throw "Agent version creation failed: $($_.Exception.Message). Response: $($_.ErrorDetails.Message)"
}

Write-Host "Agent version created: id=$($result.id) version=$($result.version)"
$result | ConvertTo-Json -Depth 10
