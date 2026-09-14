<#
.SYNOPSIS
    Lists mobile apps managed by Intune.

.DESCRIPTION
    Route:          GET /api/apps/mobile-apps
    Query params:   displayName (optional filter), top (default 50, max 100), includeRaw
    Graph endpoint: GET /deviceAppManagement/mobileApps
    API version:    v1.0
    Permission:     DeviceManagementApps.Read.All
    Example response:
      { "query": "...", "count": 1, "items": [ { "id": "...", "displayName": "Company Portal", "publishingState": "published" } ] }
#>

using namespace System.Net

param($Request, $TriggerMetadata)

$displayName = $Request.Query.displayName
$top = [int]($Request.Query.top ?? 50)
$includeRaw = [bool]::Parse($Request.Query.includeRaw ?? 'false')

if ($top -gt 100) {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 400 -Message "top must be <= 100 (got $top).")
    return
}

$filter = if ($displayName) { "displayName eq '$displayName'" } else { $null }

try {
    $result = Invoke-GraphRequest -Path '/deviceAppManagement/mobileApps' -ApiVersion 'v1.0' -Filter $filter -Top $top -MaxPages 10
}
catch {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 502 -Message 'Graph request failed.' -GraphError $_.TargetObject)
    return
}

$response = ConvertTo-AgentResponse -Query "mobile apps (displayName=$displayName)" -Items $result.Items -Truncated $result.Truncated -Warnings $result.Warnings -EntityType 'mobileApp' -IncludeRaw:$includeRaw -ApiVersionUsed 'v1.0'

Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Headers    = @{ 'Content-Type' = 'application/json' }
        Body       = ($response | ConvertTo-Json -Depth 20)
    })
