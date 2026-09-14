<#
.SYNOPSIS
    Tenant-wide snapshot: device counts by platform, compliance counts, policy counts, and
    a small preview of the top policy conflicts. Intended as the agent's opening move for
    broad questions ("what does my Intune environment look like?").

.DESCRIPTION
    Route:          GET /api/meta/tenant-overview
    Graph endpoint: GET /deviceManagement/managedDeviceOverview
                    GET /deviceManagement/managedDevices?$filter=complianceState eq '...'&$count=true&$top=1
                    GET /deviceManagement/configurationPolicies?$count=true&$top=1
                    GET /deviceManagement/deviceConfigurations?$count=true&$top=1
                    GET /deviceManagement/deviceCompliancePolicies?$count=true&$top=1
    API version:    v1.0 for managedDeviceOverview/managedDevices/deviceConfigurations/
                    deviceCompliancePolicies; beta for configurationPolicies count (see
                    GetConfigurationPolicies for why).
    Permission:     DeviceManagementManagedDevices.Read.All, DeviceManagementConfiguration.Read.All
    Example response:
      { "query": "tenant overview", "count": 1, "items": [ {
          "platformSummary": { "windows": 120, "ios": 40 },
          "complianceSummary": { "compliant": 140, "noncompliant": 20 },
          "policyCounts": { "configurationPolicies": 15, "deviceConfigurations": 8, "deviceCompliancePolicies": 5 },
          "topConflictsPreview": [ { "policyName": "Defender baseline", "conflictDeviceCount": 3 } ]
      } ] }
#>

using namespace System.Net

param($Request, $TriggerMetadata)

$warnings = [System.Collections.Generic.List[string]]::new()

try {
    $overview = Invoke-GraphRequest -Path '/deviceManagement/managedDeviceOverview' -ApiVersion 'v1.0'
    $platformSummary = $overview.Items[0].deviceOperatingSystemSummary
}
catch {
    $warnings.Add("Could not read managedDeviceOverview: $($_.Exception.Message)")
    $platformSummary = $null
}

function Get-CountSafe([string]$Path, [string]$ApiVersion, [string]$Filter) {
    try {
        $r = Invoke-GraphRequest -Path $Path -ApiVersion $ApiVersion -Filter $Filter -ConsistencyLevelEventual -Top 1
        return [int]($r.Items[0].'@odata.count' ?? 0)
    }
    catch {
        $warnings.Add("Could not count '$Path' (filter='$Filter'): $($_.Exception.Message)")
        return $null
    }
}

$complianceSummary = [ordered]@{
    compliant    = Get-CountSafe -Path '/deviceManagement/managedDevices' -ApiVersion 'v1.0' -Filter "complianceState eq 'compliant'"
    noncompliant = Get-CountSafe -Path '/deviceManagement/managedDevices' -ApiVersion 'v1.0' -Filter "complianceState eq 'noncompliant'"
}

$policyCounts = [ordered]@{
    configurationPolicies    = Get-CountSafe -Path '/deviceManagement/configurationPolicies' -ApiVersion 'beta' -Filter $null
    deviceConfigurations     = Get-CountSafe -Path '/deviceManagement/deviceConfigurations' -ApiVersion 'v1.0' -Filter $null
    deviceCompliancePolicies = Get-CountSafe -Path '/deviceManagement/deviceCompliancePolicies' -ApiVersion 'v1.0' -Filter $null
}

$topConflictsPreview = @()
try {
    $policiesResult = Invoke-GraphRequest -Path '/deviceManagement/configurationPolicies' -ApiVersion 'beta' -Select 'id,name' -Top 10 -MaxPages 1
    foreach ($policy in $policiesResult.Items) {
        try {
            $summaryResult = Invoke-GraphRequest -Path "/deviceManagement/configurationPolicies/$($policy.id)/deviceStateSummary" -ApiVersion 'beta'
            $summary = $summaryResult.SingleResult ?? $summaryResult.Items[0]
            $conflictCount = [int]($summary.conflictCount ?? 0)
            if ($conflictCount -gt 0) {
                $topConflictsPreview += [pscustomobject]@{ policyId = $policy.id; policyName = $policy.name; conflictDeviceCount = $conflictCount }
            }
        }
        catch { continue }
    }
}
catch {
    $warnings.Add("Could not build topConflictsPreview: $($_.Exception.Message). Call GET /api/conflicts/policy-conflicts for full detail.")
}

$overviewItem = [pscustomobject]@{
    platformSummary     = $platformSummary
    complianceSummary   = $complianceSummary
    policyCounts        = $policyCounts
    topConflictsPreview = @($topConflictsPreview | Sort-Object conflictDeviceCount -Descending | Select-Object -First 5)
}

$response = ConvertTo-AgentResponse -Query 'tenant overview' -Items @($overviewItem) -Warnings $warnings -IncludeRaw -ApiVersionUsed 'v1.0+beta'

Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Headers    = @{ 'Content-Type' = 'application/json' }
        Body       = ($response | ConvertTo-Json -Depth 20)
    })
