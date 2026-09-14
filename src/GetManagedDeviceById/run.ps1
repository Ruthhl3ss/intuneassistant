<#
.SYNOPSIS
    Gets full hardware/enrolment detail for one managed device by its Intune device ID.

.DESCRIPTION
    Route:          GET /api/devices/managed-devices/{deviceId}
    Graph endpoint: GET /deviceManagement/managedDevices/{deviceId}
    API version:    v1.0
    Permission:     DeviceManagementManagedDevices.Read.All
    Example response:
      { "query": "device abc-123", "count": 1, "items": [ { "id": "abc-123", "deviceName": "LAPTOP-01", ... } ] }
#>

using namespace System.Net

param($Request, $TriggerMetadata)

$deviceId = $Request.Params.deviceId
$includeRaw = [bool]::Parse($Request.Query.includeRaw ?? 'true')

if (-not $deviceId -or -not [guid]::TryParse($deviceId, [ref][guid]::Empty)) {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 400 -Message "deviceId must be a valid GUID, got '$deviceId'.")
    return
}

try {
    $result = Invoke-GraphRequest -Path "/deviceManagement/managedDevices/$deviceId" -ApiVersion 'v1.0'
}
catch {
    $status = if ($_.TargetObject.statusCode -eq 404) { 404 } else { 502 }
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode $status -Message 'Graph request failed or device not found.' -GraphError $_.TargetObject)
    return
}

$response = ConvertTo-AgentResponse -Query "device $deviceId" -Items $result.Items -EntityType 'managedDevice' -IncludeRaw:$includeRaw -ApiVersionUsed 'v1.0'

Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Headers    = @{ 'Content-Type' = 'application/json' }
        Body       = ($response | ConvertTo-Json -Depth 20)
    })
