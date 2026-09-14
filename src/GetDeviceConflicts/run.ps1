<#
.SYNOPSIS
    Gets every policy in conflict or error state for one device, ordered by severity
    (error before conflict).

.DESCRIPTION
    Route:          GET /api/conflicts/device-conflicts/{deviceId}
    Graph endpoint: GET /deviceManagement/managedDevices/{deviceId}/deviceConfigurationStates
                    GET /deviceManagement/managedDevices/{deviceId}/deviceCompliancePolicyStates
    API version:    v1.0 for both — legacy device configuration and compliance policy states
                    are stable on v1.0. Settings Catalog conflicts are not exposed per-device
                    in Graph today; use GetPolicyConflicts for tenant-wide Settings Catalog
                    conflict detection and cross-reference the device's assignments instead.
    Permission:     DeviceManagementManagedDevices.Read.All, DeviceManagementConfiguration.Read.All
    Example response:
      { "query": "...", "count": 1, "items": [
          { "source": "deviceConfiguration", "displayName": "Wi-Fi profile", "state": "error", "severityRank": 0 } ] }
#>

using namespace System.Net

param($Request, $TriggerMetadata)

$deviceId = $Request.Params.deviceId
$includeRaw = [bool]::Parse($Request.Query.includeRaw ?? 'false')

if (-not $deviceId -or -not [guid]::TryParse($deviceId, [ref][guid]::Empty)) {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 400 -Message "deviceId must be a valid GUID, got '$deviceId'.")
    return
}

$warnings = [System.Collections.Generic.List[string]]::new()
$findings = [System.Collections.Generic.List[object]]::new()
$severityRank = @{ error = 0; conflict = 1 }

try {
    $configStates = Invoke-GraphRequest -Path "/deviceManagement/managedDevices/$deviceId/deviceConfigurationStates" -ApiVersion 'v1.0' -MaxPages 5
    foreach ($state in $configStates.Items) {
        if ($state.state -in @('error', 'conflict')) {
            $findings.Add([pscustomobject]@{
                    source       = 'deviceConfiguration'
                    id           = $state.id
                    displayName  = $state.displayName ?? $state.settingName
                    state        = $state.state
                    severityRank = $severityRank[$state.state]
                })
        }
    }
}
catch {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 502 -Message 'Graph request failed reading deviceConfigurationStates.' -GraphError $_.TargetObject)
    return
}

try {
    $complianceStates = Invoke-GraphRequest -Path "/deviceManagement/managedDevices/$deviceId/deviceCompliancePolicyStates" -ApiVersion 'v1.0' -MaxPages 5
    foreach ($state in $complianceStates.Items) {
        if ($state.state -in @('error', 'conflict')) {
            $findings.Add([pscustomobject]@{
                    source       = 'compliancePolicy'
                    id           = $state.id
                    displayName  = $state.displayName
                    state        = $state.state
                    severityRank = $severityRank[$state.state]
                })
        }
    }
}
catch {
    $warnings.Add("Could not read deviceCompliancePolicyStates: $($_.Exception.Message)")
}

$ordered = $findings | Sort-Object severityRank

$response = ConvertTo-AgentResponse -Query "conflicts for device $deviceId" -Items @($ordered) -Warnings $warnings -IncludeRaw:$includeRaw -ApiVersionUsed 'v1.0'

Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Headers    = @{ 'Content-Type' = 'application/json' }
        Body       = ($response | ConvertTo-Json -Depth 20)
    })
