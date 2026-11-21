#Requires -Version 7.6
<#
.SYNOPSIS
    Sends the same prompt to a Foundry agent repeatedly to compare response consistency.

.DESCRIPTION
    Calls POST {ProjectEndpoint}/openai/v1/responses with an agent_reference once per iteration
    and writes one object per response, followed by a summary of distinct responses.

    Foundry rejects temperature on Responses requests that reference an agent, so temperature
    must be part of an agent version. When Temperature is supplied, the script copies the source
    agent version's definition (model, instructions, and tools), sets the temperature, and saves
    it as a new version of a separate test agent (default '<AgentName>-temperature-test').
    The source agent and its latest version are not changed. Test agent versions are retained.

    Requires `az login` with access to the Foundry project.

.PARAMETER AgentName
    Optional. Source agent to test. Defaults to 'intune-assistant'.

.PARAMETER AgentVersion
    Optional. Source agent version. Defaults to the latest version.

.PARAMETER ApiVersion
    Optional. Foundry Agents API version. Defaults to 'v1'.

.PARAMETER Iterations
    Optional. Number of requests to send. Defaults to 20.

.PARAMETER ProjectEndpoint
    Foundry project endpoint, e.g. https://<account>.services.ai.azure.com/api/projects/<project>.

.PARAMETER Prompt
    Optional. Prompt sent on every iteration. Defaults to 'Describe Microsoft Intune in 5 words'.

.PARAMETER Temperature
    Optional. Sampling temperature (0-2). When supplied, a test agent version is created with it.

.PARAMETER TestAgentName
    Optional. Agent that receives temperature test versions. Defaults to '<AgentName>-temperature-test'.

.EXAMPLE
    ./scripts/test-agent-consistency.ps1 -ProjectEndpoint $outputs.foundryProjectEndpoint.value -AgentVersion 3

    Sends the default prompt 20 times to version 3 of 'intune-assistant'.

.EXAMPLE
    ./scripts/test-agent-consistency.ps1 -ProjectEndpoint $outputs.foundryProjectEndpoint.value -Temperature 0 -Iterations 10 -Verbose

    Creates a temperature-0 copy of the latest 'intune-assistant' version and sends the prompt 10 times.
#>

#region Parameters
[CmdletBinding()]
param (
    [Parameter(Mandatory = $false, HelpMessage = "Source agent to test.")]
    [ValidateNotNullOrEmpty()]
    [string]$AgentName = "intune-assistant",

    [Parameter(Mandatory = $false, HelpMessage = "Source agent version. Defaults to the latest version.")]
    [ValidateNotNullOrEmpty()]
    [string]$AgentVersion,

    [Parameter(Mandatory = $false, HelpMessage = "Foundry Agents API version.")]
    [ValidateNotNullOrEmpty()]
    [string]$ApiVersion = "v1",

    [Parameter(Mandatory = $false, HelpMessage = "Number of requests to send.")]
    [ValidateRange(1, 1000)]
    [int]$Iterations = 20,

    [Parameter(Mandatory = $true, HelpMessage = "Foundry project endpoint, e.g. https://<account>.services.ai.azure.com/api/projects/<project>.")]
    [ValidateNotNullOrEmpty()]
    [string]$ProjectEndpoint,

    [Parameter(Mandatory = $false, HelpMessage = "Prompt sent on every iteration.")]
    [ValidateNotNullOrEmpty()]
    [string]$Prompt = "Describe Microsoft Intune in 5 words",

    [Parameter(Mandatory = $false, HelpMessage = "Sampling temperature for a test agent version.")]
    [ValidateRange(0.0, 2.0)]
    [double]$Temperature,

    [Parameter(Mandatory = $false, HelpMessage = "Agent that receives temperature test versions.")]
    [ValidateNotNullOrEmpty()]
    [string]$TestAgentName
)
#endregion Parameters

#region Import Modules
# No modules required.
#endregion Import Modules

#region Functions
function Get-ResponseText {
    param (
        [Parameter(Mandatory = $true)]
        [object]$Response
    )

    if ($Response.PSObject.Properties["output_text"] -and -not [string]::IsNullOrWhiteSpace($Response.output_text)) {
        return ([string]$Response.output_text -replace '\s+', ' ').Trim()
    }

    $parts = foreach ($item in @($Response.output)) {
        if ($item.type -eq "message") {
            foreach ($content in @($item.content)) {
                if ($content.type -eq "output_text") {
                    $content.text
                }
            }
        }
    }
    return ((@($parts) -join ' ') -replace '\s+', ' ').Trim()
}
#endregion Functions

#region Execution
$ProjectEndpoint = $ProjectEndpoint.TrimEnd('/')
if ($ProjectEndpoint -notmatch '^https://[^./]+\.services\.ai\.azure\.com/api/projects/[^/?#]+$') {
    throw "ProjectEndpoint must be https://<account>.services.ai.azure.com/api/projects/<project>, not the Cognitive Services account endpoint."
}
$useTemperature = $PSBoundParameters.ContainsKey("Temperature")
if (-not $TestAgentName) {
    $TestAgentName = "$AgentName-temperature-test"
}
if ($useTemperature -and $TestAgentName -eq $AgentName) {
    throw "TestAgentName must differ from AgentName so the source agent's latest version is not changed."
}

Write-Verbose -Message "Acquiring token for Foundry project scope."
try {
    $token = az account get-access-token --resource "https://ai.azure.com" --query accessToken --output tsv
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($token)) {
        throw "No access token returned for https://ai.azure.com. Run ``az login`` first."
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

$sourceUri = if ($AgentVersion) {
    "$ProjectEndpoint/agents/$AgentName/versions/$AgentVersion`?api-version=$ApiVersion"
}
else {
    "$ProjectEndpoint/agents/$AgentName`?api-version=$ApiVersion"
}
Write-Verbose -Message "Reading source agent from '$sourceUri'."
try {
    $source = Invoke-RestMethod -Uri $sourceUri -Method Get -Headers $headers -ErrorAction Stop
    if (-not $AgentVersion) {
        $source = $source.versions.latest
    }
}
catch {
    throw "Failed to read agent '$AgentName': $($_.Exception.Message) Response: $($_.ErrorDetails.Message)"
}
Write-Verbose -Message "Done."

$targetAgentName = $AgentName
$targetVersion = [string]$source.version
if ($useTemperature) {
    $definition = $source.definition
    $definition | Add-Member -NotePropertyName "temperature" -NotePropertyValue $Temperature -Force
    $description = "Temperature $Temperature test copy of $AgentName version $($source.version)."
    $createAgentBody = @{
        name        = $TestAgentName
        description = $description
        definition  = $definition
    } | ConvertTo-Json -Depth 100
    $createVersionBody = @{
        description = $description
        definition  = $definition
    } | ConvertTo-Json -Depth 100

    Write-Verbose -Message "Creating test agent '$TestAgentName' with temperature $Temperature."
    try {
        $result = Invoke-RestMethod -Uri "$ProjectEndpoint/agents?api-version=$ApiVersion" -Method Post -Headers $headers -Body $createAgentBody -SkipHttpErrorCheck -StatusCodeVariable "createAgentStatusCode" -ErrorAction Stop
        if ($createAgentStatusCode -eq 409) {
            Write-Verbose -Message "Test agent exists (409), creating a new version."
            $result = Invoke-RestMethod -Uri "$ProjectEndpoint/agents/$TestAgentName/versions?api-version=$ApiVersion" -Method Post -Headers $headers -Body $createVersionBody -ErrorAction Stop
        }
        elseif ($createAgentStatusCode -lt 200 -or $createAgentStatusCode -ge 300) {
            throw "HTTP $createAgentStatusCode. Response: $($result | ConvertTo-Json -Depth 10 -Compress)"
        }
    }
    catch {
        throw "Failed to create test agent '$TestAgentName': $($_.Exception.Message) Response: $($_.ErrorDetails.Message)"
    }
    $targetAgentName = $TestAgentName
    $targetVersion = if ($result.PSObject.Properties["versions"]) { [string]$result.versions.latest.version } else { [string]$result.version }
    Write-Verbose -Message "Done."
}

$responsesUri = "$ProjectEndpoint/openai/v1/responses"
$requestBody = @{
    input           = $Prompt
    agent_reference = @{
        type    = "agent_reference"
        name    = $targetAgentName
        version = $targetVersion
    }
} | ConvertTo-Json -Depth 10

$temperatureLabel = if ($useTemperature) { $Temperature } else { "agent default" }
Write-Verbose -Message "Sending $Iterations request(s) to '$targetAgentName' version $targetVersion (temperature: $temperatureLabel)."
$results = [System.Collections.Generic.List[object]]::new()
foreach ($iteration in 1..$Iterations) {
    $attempt = 0
    while ($true) {
        $attempt++
        $response = Invoke-RestMethod -Uri $responsesUri -Method Post -Headers $headers -Body $requestBody -SkipHttpErrorCheck -StatusCodeVariable "statusCode" -ResponseHeadersVariable "responseHeaders" -ErrorAction Stop
        if ($statusCode -eq 429 -and $attempt -le 5) {
            $retryAfter = 0
            $retryAfterHeader = $responseHeaders["Retry-After"] | Select-Object -First 1
            if (-not [int]::TryParse([string]$retryAfterHeader, [ref]$retryAfter) -or $retryAfter -lt 1) {
                $retryAfter = [math]::Pow(2, $attempt)
            }
            Write-Verbose -Message "Iteration ${iteration}: rate limited, retrying in $retryAfter second(s)."
            Start-Sleep -Seconds $retryAfter
            continue
        }
        if ($statusCode -lt 200 -or $statusCode -ge 300) {
            throw "Iteration $iteration failed with HTTP $statusCode. Response: $($response | ConvertTo-Json -Depth 10 -Compress)"
        }
        break
    }

    $result = [pscustomobject]@{
        Iteration = $iteration
        Text      = Get-ResponseText -Response $response
    }
    $results.Add($result)
    Write-Output $result
}

$groups = @($results | Group-Object -Property Text | Sort-Object -Property Count -Descending)
Write-Host ""
Write-Host "Agent: $targetAgentName version $targetVersion | Temperature: $temperatureLabel | Distinct responses: $($groups.Count) of $Iterations"
$groups | Format-Table -Property Count, Name -AutoSize -Wrap | Out-String | Write-Host
#endregion Execution
