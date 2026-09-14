<#
.SYNOPSIS
    Gets the assignments for any policy type, resolving group object IDs to display names
    and flagging include/exclude, "All Users"/"All Devices" virtual groups, and filters.

.DESCRIPTION
    Route:          GET /api/policies/{policyType}/{policyId}/assignments
                    policyType is one of: configurationPolicies, deviceConfigurations,
                    deviceCompliancePolicies, mobileApps
    Graph endpoint: GET /deviceManagement/{policyType}/{policyId}/assignments
                    GET /groups/{id}?$select=id,displayName  (per unique group target, to resolve names)
    API version:    beta for configurationPolicies (Settings Catalog assignments are richer
                    on beta), v1.0 for the others. Group name resolution always v1.0.
    Permission:     DeviceManagementConfiguration.Read.All or DeviceManagementApps.Read.All
                    (depending on policyType), Group.Read.All
    Example response:
      { "query": "...", "count": 2, "items": [
          { "target": "group", "groupId": "...", "groupDisplayName": "Finance Laptops", "intent": "include" },
          { "target": "allDevices", "intent": "include", "filter": null }
      ] }
#>

using namespace System.Net

param($Request, $TriggerMetadata)

$allowedPolicyTypes = @('configurationPolicies', 'deviceConfigurations', 'deviceCompliancePolicies', 'mobileApps')
$policyType = $Request.Params.policyType
$policyId = $Request.Params.policyId

if ($policyType -notin $allowedPolicyTypes) {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 400 -Message "policyType must be one of: $($allowedPolicyTypes -join ', '). Got '$policyType'.")
    return
}
if (-not $policyId -or -not [guid]::TryParse($policyId, [ref][guid]::Empty)) {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 400 -Message "policyId must be a valid GUID, got '$policyId'.")
    return
}

$apiVersion = if ($policyType -eq 'configurationPolicies') { 'beta' } else { 'v1.0' }

try {
    $result = Invoke-GraphRequest -Path "/deviceManagement/$policyType/$policyId/assignments" -ApiVersion $apiVersion -MaxPages 5
}
catch {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 502 -Message 'Graph request failed.' -GraphError $_.TargetObject)
    return
}

$groupNameCache = @{}
$resolved = foreach ($assignment in $result.Items) {
    $targetType = $assignment.target.'@odata.type' -replace '#microsoft.graph.', ''
    $entry = [ordered]@{
        target = $targetType
        intent = if ($assignment.intent) { $assignment.intent } else { 'include' }
    }

    if ($targetType -eq 'groupAssignmentTarget' -or $targetType -eq 'exclusionGroupAssignmentTarget') {
        $groupId = $assignment.target.groupId
        $entry.target = if ($targetType -eq 'exclusionGroupAssignmentTarget') { 'group' } else { 'group' }
        $entry.intent = if ($targetType -eq 'exclusionGroupAssignmentTarget') { 'exclude' } else { 'include' }
        $entry.groupId = $groupId

        if (-not $groupNameCache.ContainsKey($groupId)) {
            try {
                $groupResult = Invoke-GraphRequest -Path "/groups/$groupId" -ApiVersion 'v1.0' -Select 'id,displayName'
                $groupNameCache[$groupId] = $groupResult.Items[0].displayName
            }
            catch {
                $groupNameCache[$groupId] = $null
            }
        }
        $entry.groupDisplayName = $groupNameCache[$groupId]
    }
    elseif ($targetType -eq 'allDevicesAssignmentTarget') {
        $entry.target = 'allDevices'
    }
    elseif ($targetType -eq 'allLicensedUsersAssignmentTarget') {
        $entry.target = 'allUsers'
    }

    if ($assignment.target.deviceAndAppManagementAssignmentFilterId) {
        $entry.filterId = $assignment.target.deviceAndAppManagementAssignmentFilterId
        $entry.filterType = $assignment.target.deviceAndAppManagementAssignmentFilterType
    }

    [pscustomobject]$entry
}

$response = ConvertTo-AgentResponse -Query "assignments for $policyType/$policyId" -Items @($resolved) -Truncated $result.Truncated -Warnings $result.Warnings -IncludeRaw -ApiVersionUsed $apiVersion

Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Headers    = @{ 'Content-Type' = 'application/json' }
        Body       = ($response | ConvertTo-Json -Depth 20)
    })
