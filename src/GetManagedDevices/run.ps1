<#
.SYNOPSIS
    Lists Intune-managed devices, with common filters.

.DESCRIPTION
    Route:          GET /api/devices/managed-devices
    Query params:   os (Windows|iOS|Android|macOS|...), complianceState (compliant|noncompliant|...),
                    ownerType (company|personal), userPrincipalName, enrolledAfter (ISO 8601 date),
                    top (default 50, max 200), includeRaw (true/false)
    Graph endpoint: GET /deviceManagement/managedDevices
    API version:    v1.0
    Permission:     DeviceManagementManagedDevices.Read.All
    Example response:
      { "query": "...", "count": 3, "truncated": false, "items": [ { "id": "...", "deviceName": "...", "complianceState": "compliant" } ], "warnings": [] }
#>

using namespace System.Net

param($Request, $TriggerMetadata)

$os = $Request.Query.os
$complianceState = $Request.Query.complianceState
$ownerType = $Request.Query.ownerType
$upn = $Request.Query.userPrincipalName
$enrolledAfter = $Request.Query.enrolledAfter
$top = [int]($Request.Query.top ?? 50)
$includeRaw = [bool]::Parse($Request.Query.includeRaw ?? 'false')

if ($top -gt 200) {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 400 -Message "top must be <= 200 (got $top).")
    return
}

$filterClauses = [System.Collections.Generic.List[string]]::new()
if ($os) { $filterClauses.Add("operatingSystem eq '$os'") }
if ($complianceState) { $filterClauses.Add("complianceState eq '$complianceState'") }
if ($ownerType) { $filterClauses.Add("ownerType eq '$ownerType'") }
if ($upn) { $filterClauses.Add("userPrincipalName eq '$upn'") }
if ($enrolledAfter) {
    $parsedDate = $null
    if (-not [DateTime]::TryParse($enrolledAfter, [ref]$parsedDate)) {
        Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 400 -Message "enrolledAfter is not a valid date: '$enrolledAfter'.")
        return
    }
    $filterClauses.Add("enrolledDateTime ge $($parsedDate.ToUniversalTime().ToString('o'))")
}

$filter = if ($filterClauses.Count -gt 0) { $filterClauses -join ' and ' } else { $null }

try {
    $result = Invoke-GraphRequest -Path '/deviceManagement/managedDevices' -ApiVersion 'v1.0' -Filter $filter -Top $top -MaxPages 10
}
catch {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 502 -Message 'Graph request failed.' -GraphError $_.TargetObject)
    return
}

$response = ConvertTo-AgentResponse -Query "managed devices (os=$os, complianceState=$complianceState, ownerType=$ownerType, userPrincipalName=$upn, enrolledAfter=$enrolledAfter)" `
    -Items $result.Items -Truncated $result.Truncated -Warnings $result.Warnings -EntityType 'managedDevice' -IncludeRaw:$includeRaw -ApiVersionUsed 'v1.0'

Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Headers    = @{ 'Content-Type' = 'application/json' }
        Body       = ($response | ConvertTo-Json -Depth 20)
    })
