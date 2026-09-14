<#
.SYNOPSIS
    Lists legacy device configuration profiles.

.DESCRIPTION
    Route:          GET /api/policies/device-configurations
    Query params:   policyId (optional), displayName (optional), top (default 50, max 100), includeRaw
    Graph endpoint: GET /deviceManagement/deviceConfigurations
                    GET /deviceManagement/deviceConfigurations/{id}
    API version:    v1.0
    Permission:     DeviceManagementConfiguration.Read.All
    Example response:
      { "query": "...", "count": 1, "items": [ { "id": "...", "displayName": "Wi-Fi profile" } ] }
#>

using namespace System.Net

param($Request, $TriggerMetadata)

$policyId = $Request.Query.policyId
$displayName = $Request.Query.displayName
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
        $result = Invoke-GraphRequest -Path "/deviceManagement/deviceConfigurations/$policyId" -ApiVersion 'v1.0'
        $queryDesc = "device configuration $policyId"
    }
    else {
        $filter = if ($displayName) { "displayName eq '$displayName'" } else { $null }
        $result = Invoke-GraphRequest -Path '/deviceManagement/deviceConfigurations' -ApiVersion 'v1.0' -Filter $filter -Top $top -MaxPages 10
        $queryDesc = "device configurations (displayName=$displayName)"
    }
}
catch {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 502 -Message 'Graph request failed.' -GraphError $_.TargetObject)
    return
}

$response = ConvertTo-AgentResponse -Query $queryDesc -Items $result.Items -Truncated $result.Truncated -Warnings $result.Warnings -EntityType 'deviceConfiguration' -IncludeRaw:$includeRaw -ApiVersionUsed 'v1.0'

Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Headers    = @{ 'Content-Type' = 'application/json' }
        Body       = ($response | ConvertTo-Json -Depth 20)
    })
