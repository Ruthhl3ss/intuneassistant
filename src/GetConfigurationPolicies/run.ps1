<#
.SYNOPSIS
    Lists Settings Catalog policies (configurationPolicies), optionally with their full
    settings tree expanded.

.DESCRIPTION
    Route:          GET /api/policies/configuration-policies
    Query params:   policyId (optional — get one policy by ID instead of listing),
                     displayName (optional — filter by exact name), expandSettings (true/false,
                     default false — settings trees are large, only expand when needed),
                     top (default 50, max 100), includeRaw (true/false)
    Graph endpoint: GET /deviceManagement/configurationPolicies
                    GET /deviceManagement/configurationPolicies/{id}?$expand=settings
    API version:    beta — the configurationPolicies (Settings Catalog) surface and its
                    settings expansion are richer/more current on beta; verify against
                    https://learn.microsoft.com/en-us/graph/api/resources/intune-graph-overview
                    before relying on v1.0 parity in your tenant's Graph SDK/API generation.
    Permission:     DeviceManagementConfiguration.Read.All
    Example response:
      { "query": "...", "count": 1, "items": [ { "id": "...", "name": "Defender baseline", "settingCount": 12 } ] }
#>

using namespace System.Net

param($Request, $TriggerMetadata)

$policyId = $Request.Query.policyId
$displayName = $Request.Query.displayName
$expandSettings = [bool]::Parse($Request.Query.expandSettings ?? 'false')
$top = [int]($Request.Query.top ?? 50)
$includeRaw = [bool]::Parse($Request.Query.includeRaw ?? 'false')

if ($top -gt 100) {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 400 -Message "top must be <= 100 (got $top).")
    return
}

try {
    if ($policyId) {
        if (-not [guid]::TryParse($policyId, [ref][guid]::Empty)) {
            Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 400 -Message "policyId must be a valid GUID, got '$policyId'.")
            return
        }
        $expand = if ($expandSettings) { 'settings' } else { $null }
        $result = Invoke-GraphRequest -Path "/deviceManagement/configurationPolicies/$policyId" -ApiVersion 'beta' -Expand $expand
        $queryDesc = "configuration policy $policyId"
    }
    else {
        $filter = if ($displayName) { "name eq '$displayName'" } else { $null }
        $result = Invoke-GraphRequest -Path '/deviceManagement/configurationPolicies' -ApiVersion 'beta' -Filter $filter -Top $top -MaxPages 10
        $queryDesc = "configuration policies (displayName=$displayName)"
    }
}
catch {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 502 -Message 'Graph request failed.' -GraphError $_.TargetObject)
    return
}

$response = ConvertTo-AgentResponse -Query $queryDesc -Items $result.Items -Truncated $result.Truncated -Warnings $result.Warnings -EntityType 'configurationPolicy' -IncludeRaw:($includeRaw -or $expandSettings) -ApiVersionUsed 'beta'

Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Headers    = @{ 'Content-Type' = 'application/json' }
        Body       = ($response | ConvertTo-Json -Depth 30)
    })
