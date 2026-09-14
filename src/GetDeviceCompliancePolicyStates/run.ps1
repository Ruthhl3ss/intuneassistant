<#
.SYNOPSIS
    Gets compliance policy state per policy for one device.

.DESCRIPTION
    Route:          GET /api/devices/managed-devices/{deviceId}/compliance-states
    Graph endpoint: GET /deviceManagement/managedDevices/{deviceId}/deviceCompliancePolicyStates
    API version:    v1.0
    Permission:     DeviceManagementManagedDevices.Read.All, DeviceManagementConfiguration.Read.All
    Example response:
      { "query": "...", "count": 1, "items": [ { "id": "...", "displayName": "Baseline compliance", "state": "nonCompliant" } ] }
#>

using namespace System.Net

param($Request, $TriggerMetadata)

$deviceId = $Request.Params.deviceId
$includeRaw = [bool]::Parse($Request.Query.includeRaw ?? 'false')

if (-not $deviceId -or -not [guid]::TryParse($deviceId, [ref][guid]::Empty)) {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 400 -Message "deviceId must be a valid GUID, got '$deviceId'.")
    return
}

try {
    $result = Invoke-GraphRequest -Path "/deviceManagement/managedDevices/$deviceId/deviceCompliancePolicyStates" -ApiVersion 'v1.0' -MaxPages 5
}
catch {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 502 -Message 'Graph request failed.' -GraphError $_.TargetObject)
    return
}

$response = ConvertTo-AgentResponse -Query "compliance policy states for device $deviceId" -Items $result.Items -Truncated $result.Truncated -Warnings $result.Warnings -IncludeRaw:$includeRaw -ApiVersionUsed 'v1.0'

Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Headers    = @{ 'Content-Type' = 'application/json' }
        Body       = ($response | ConvertTo-Json -Depth 20)
    })
