#Requires -Version 7.4
<#
.SYNOPSIS
    Creates or updates the Foundry agent (system instructions + OpenAPI tool with managed-identity
    auth) against a deployed Foundry project. Run after `az deployment sub create` for main.bicep.

.DESCRIPTION
    The agent definition itself is not an ARM/Bicep resource type today (see
    docs/ARCHITECTURE.md "Foundry agent + tool: ARM-deployable?") - it is created via the
    Foundry Agent Service REST API against the project endpoint. This script is the scripted,
    non-portal equivalent, intended to run as a step in .github/workflows/deploy.yml right
    after the Bicep deployment, authenticated with the same OIDC federated credential used
    for the infrastructure deployment (it needs Cognitive Services Contributor / Azure AI
    Developer on the Foundry project to create agents).

    This targets the current Microsoft Foundry **Agents (v1)** API - a "prompt agent"
    (definition.kind = "prompt") - not the deprecated Assistants-compatible surface
    (POST .../assistants). An earlier version of this script targeted /assistants; agents
    created that way show up in the Foundry portal under "Assistants are not yet supported /
    Update your agents" and must be recreated through the /agents API, which is what this
    script now does. Confirmed against:
      https://learn.microsoft.com/en-us/azure/foundry/agents/quickstarts/prompt-agent
      https://learn.microsoft.com/en-us/rest/api/microsoft-foundry/aiproject
      https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/tools/openapi
    OpenAPI authentication uses a project connection with authType ProjectManagedIdentity.
    The script creates or updates the intune-assistant-api-<projectName> connection using ARM API
    2025-06-01, then references its full resource ID in the tool's project_connection auth.
    The deploying identity needs permission to write project connections in addition to
    creating agents. The project's managed identity must be allowed through Function App
    Easy Auth (configured by main.bicep). No Graph permissions are needed by that identity.
    Select the subscription containing the Foundry account with az account set first.

    Behavior: POSTs to {ProjectEndpoint}/agents?api-version=v1 to create the agent (this also
    creates version 1). If the agent already exists (409), falls back to POSTing a new version
    at {ProjectEndpoint}/agents/{AgentName}/versions?api-version=v1 instead, so re-running this
    script after an instructions/tool change updates the agent rather than failing.

    The Foundry agents API expects the OpenAPI document as a JSON object, and PowerShell 7.4
    has no native YAML support. This repo intentionally avoids third-party module
    dependencies, so the script uses the `yq` binary to convert the YAML spec to JSON.

    Progress is written to the verbose stream (use -Verbose). The created agent or agent
    version is written to the output stream as JSON.

.PARAMETER AgentName
    Optional. Name of the Foundry agent to create or update. Defaults to 'intune-assistant'.

.PARAMETER ApiVersion
    Optional. Foundry Agents API version used in the requests. Defaults to 'v1'.

.PARAMETER FunctionAppAudience
    Client ID (GUID) of the Function App's Entra app registration (from output functionAppClientId).

.PARAMETER FunctionAppHostName
    Default host name of the deployed Function App (from output functionAppDefaultHostName).

.PARAMETER ModelDeploymentName
    Name of the Foundry model deployment to use (from output foundryModelDeploymentName).

.PARAMETER OpenApiSpecPath
    Optional. Path to the OpenAPI spec describing the Function App's tools. Defaults to
    ../openapi/intune-tools.yaml relative to this script.

.PARAMETER ProjectEndpoint
    Foundry project endpoint, e.g. https://<foundryAccountName>.services.ai.azure.com/api/projects/<projectName>
    Use the project's AI Foundry API endpoint, not the Cognitive Services account endpoint.

.EXAMPLE
    ./deploy-agent.ps1 -FunctionAppAudience "<functionAppClientId>" -FunctionAppHostName "func-intuneassistant-prd-abc123.azurewebsites.net" -ModelDeploymentName "gpt-4o" -ProjectEndpoint "https://aif-intuneassistant.services.ai.azure.com/api/projects/intuneassistant"

    Creates (or adds a new version of) the 'intune-assistant' agent using only the mandatory parameters.

.EXAMPLE
    ./deploy-agent.ps1 -AgentName "intune-assistant-dev" -ApiVersion "v1" -FunctionAppAudience "<functionAppClientId>" -FunctionAppHostName "func-intuneassistant-dev-abc123.azurewebsites.net" -ModelDeploymentName "gpt-4o" -OpenApiSpecPath "./openapi/intune-tools.yaml" -ProjectEndpoint "https://aif-intuneassistant.services.ai.azure.com/api/projects/intuneassistant" -Verbose

    Creates (or adds a new version of) a custom-named agent with an explicit API version and
    OpenAPI spec path, with verbose output.
#>

#region Parameters
[CmdletBinding()]
param (
    [Parameter(Mandatory = $false, HelpMessage = "Name of the Foundry agent to create or update.")]
    [ValidateNotNullOrEmpty()]
    [string]$AgentName = "intune-assistant",

    [Parameter(Mandatory = $false, HelpMessage = "Foundry Agents API version used in the requests.")]
    [ValidateNotNullOrEmpty()]
    [string]$ApiVersion = "v1",

    [Parameter(Mandatory = $true, HelpMessage = "Client ID (GUID) of the Function App's Entra app registration.")]
    [ValidateScript({ [guid]::TryParse($_, [ref][guid]::Empty) })]
    [string]$FunctionAppAudience,

    [Parameter(Mandatory = $true, HelpMessage = "Default host name of the deployed Function App.")]
    [ValidateNotNullOrEmpty()]
    [string]$FunctionAppHostName,

    [Parameter(Mandatory = $true, HelpMessage = "Name of the Foundry model deployment to use.")]
    [ValidateNotNullOrEmpty()]
    [string]$ModelDeploymentName,

    [Parameter(Mandatory = $false, HelpMessage = "Path to the OpenAPI spec describing the Function App's tools.")]
    [ValidateNotNullOrEmpty()]
    [string]$OpenApiSpecPath = (Join-Path -Path $PSScriptRoot -ChildPath "../openapi/intune-tools.yaml"),

    [Parameter(Mandatory = $true, HelpMessage = "Foundry project endpoint, e.g. https://<account>.services.ai.azure.com/api/projects/<project>.")]
    [ValidateNotNullOrEmpty()]
    [string]$ProjectEndpoint
)
#endregion Parameters

#region Import Modules
# No modules required.
#endregion Import Modules

#region Execution
$description = "Read-only Microsoft Intune assistant: devices, policies, apps, and conflict detection via Microsoft Graph."
$instructionsPath = Join-Path -Path $PSScriptRoot -ChildPath "../docs/agent-instructions.txt"

$ProjectEndpoint = $ProjectEndpoint.TrimEnd('/')
if ($ProjectEndpoint -notmatch '^https://(?<account>[^./]+)\.services\.ai\.azure\.com/api/projects/(?<project>[^/?#]+)$') {
    throw "ProjectEndpoint must be https://<account>.services.ai.azure.com/api/projects/<project>, not the Cognitive Services account endpoint."
}
$accountName = $Matches.account
$projectName = $Matches.project

Write-Verbose -Message "Acquiring token for Foundry project scope."
try {
    $token = az account get-access-token --resource "https://ai.azure.com" --query accessToken --output tsv
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($token)) {
        throw "No access token returned for https://ai.azure.com. Run ``az login`` (or ensure the CI OIDC identity is signed in) first."
    }
    $headers = @{
        Authorization  = "Bearer $token"
        "Content-Type" = "application/json"
    }
}
catch {
    throw "Failed to acquire an access token for Foundry project scope: $($_.Exception.Message)"
}
Write-Verbose -Message "Done."

Write-Verbose -Message "Reading OpenAPI spec from '$OpenApiSpecPath'."
try {
    $openApiYaml = Get-Content -Raw -Path $OpenApiSpecPath -ErrorAction Stop
    $openApiYaml = $openApiYaml -replace "REPLACE_WITH_FUNCTION_APP_HOSTNAME", $FunctionAppHostName
}
catch {
    throw "Failed to read OpenAPI spec '$OpenApiSpecPath': $($_.Exception.Message)"
}
Write-Verbose -Message "Done."

Write-Verbose -Message "Converting OpenAPI spec from YAML to JSON with yq."
try {
    if (-not (Get-Command -Name "yq" -ErrorAction SilentlyContinue)) {
        throw "yq is required to convert the OpenAPI YAML spec to JSON for the Foundry agents API. Install it (see .github/workflows/deploy.yml, or ``brew install yq`` locally)."
    }
    $openApiJsonText = ($openApiYaml | yq --input-format yaml --output-format json ".") -join [System.Environment]::NewLine
    if ($LASTEXITCODE -ne 0) {
        throw "yq exited with code $LASTEXITCODE."
    }
    $openApiJson = ConvertFrom-Json -InputObject $openApiJsonText -Depth 50 -ErrorAction Stop
}
catch {
    throw "Failed to convert OpenAPI spec to JSON: $($_.Exception.Message)"
}
Write-Verbose -Message "Done."

Write-Verbose -Message "Reading agent instructions from '$instructionsPath'."
try {
    $instructions = Get-Content -Raw -Path $instructionsPath -ErrorAction Stop
}
catch {
    throw "Failed to read agent instructions '$instructionsPath': $($_.Exception.Message)"
}
Write-Verbose -Message "Done."

Write-Verbose -Message "Creating or updating the project managed identity connection."
try {
    $accountIdsJson = az resource list --resource-type "Microsoft.CognitiveServices/accounts" --name $accountName --query "[].id" --output json
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to locate Foundry account '$accountName' in the selected subscription."
    }
    $accountIds = @(ConvertFrom-Json -InputObject ($accountIdsJson -join "`n") -ErrorAction Stop)
    if ($accountIds.Count -ne 1) {
        throw "Expected one Foundry account named '$accountName' in the selected subscription; found $($accountIds.Count). Select the correct subscription with az account set."
    }
    # Connection names must be unique across projects in the same Foundry account.
    $connectionId = "$($accountIds[0])/projects/$projectName/connections/intune-assistant-api-$projectName"
    $connectionBody = @{
        properties = @{
            category = "OpenAPI"
            authType = "ProjectManagedIdentity"
            target   = "https://$FunctionAppHostName"
            audience = $FunctionAppAudience
            metadata = @{ type = "openapi" }
        }
    } | ConvertTo-Json -Depth 10
    $connectionBodyPath = [System.IO.Path]::GetTempFileName()
    try {
        Set-Content -LiteralPath $connectionBodyPath -Value $connectionBody -Encoding utf8 -ErrorAction Stop
        az rest --method put `
            --url "https://management.azure.com${connectionId}?api-version=2025-06-01" `
            --body "@$connectionBodyPath" `
            --headers "Content-Type=application/json" `
            --output none
        if ($LASTEXITCODE -ne 0) {
            throw "Azure CLI failed to write project connection '$connectionId' (exit code $LASTEXITCODE). Ensure the deploying identity can write project connections."
        }
    }
    finally {
        Remove-Item -LiteralPath $connectionBodyPath -ErrorAction Stop
    }
}
catch {
    throw "Failed to configure project managed identity authentication: $($_.Exception.Message)"
}
Write-Verbose -Message "Done."

Write-Verbose -Message "Building agent definition."
try {
    $openApiTool = @{
        type    = "openapi"
        openapi = @{
            name        = "intune_assistant_api"
            description = "Read-only Microsoft Intune data (devices, policies, apps, conflicts) via Microsoft Graph."
            spec        = $openApiJson
            auth        = @{
                type            = "project_connection"
                security_scheme = @{
                    project_connection_id = $connectionId
                }
            }
        }
    }
    $definition = @{
        kind         = "prompt"
        model        = $ModelDeploymentName
        instructions = $instructions
        tools        = @($openApiTool)
    }
    $createAgentBody = @{
        name        = $AgentName
        description = $description
        definition  = $definition
    } | ConvertTo-Json -Depth 50
    $createVersionBody = @{
        description = $description
        definition  = $definition
    } | ConvertTo-Json -Depth 50
}
catch {
    throw "Failed to build agent definition: $($_.Exception.Message)"
}
Write-Verbose -Message "Done."

$createAgentUri = "$ProjectEndpoint/agents?api-version=$ApiVersion"
$createVersionUri = "$ProjectEndpoint/agents/$AgentName/versions?api-version=$ApiVersion"
$agentExists = $false

# -SkipHttpErrorCheck lets the 409 (agent already exists) be handled as a result instead of an exception.
Write-Verbose -Message "Creating agent '$AgentName' at '$createAgentUri'."
try {
    $result = Invoke-RestMethod -Uri $createAgentUri -Method Post -Headers $headers -Body $createAgentBody -SkipHttpErrorCheck -StatusCodeVariable "createAgentStatusCode" -ErrorAction Stop
    if ($createAgentStatusCode -eq 409) {
        $agentExists = $true
    }
    elseif ($createAgentStatusCode -lt 200 -or $createAgentStatusCode -ge 300) {
        throw "HTTP $createAgentStatusCode. Response: $($result | ConvertTo-Json -Depth 10 -Compress)"
    }
}
catch {
    throw "Failed to create agent '$AgentName': $($_.Exception.Message)"
}
Write-Verbose -Message "Done."

if ($agentExists) {
    Write-Verbose -Message "Agent '$AgentName' already exists (409), creating new version at '$createVersionUri'."
    try {
        $result = Invoke-RestMethod -Uri $createVersionUri -Method Post -Headers $headers -Body $createVersionBody -ErrorAction Stop
    }
    catch {
        throw "Failed to create new version of agent '$AgentName': $($_.Exception.Message) Response: $($_.ErrorDetails.Message)"
    }
    Write-Verbose -Message "Done."
}

Write-Output ($result | ConvertTo-Json -Depth 10)
#endregion Execution
