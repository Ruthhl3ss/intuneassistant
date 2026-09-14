<#
.SYNOPSIS
    Finds Settings Catalog policies with device-level conflict or error state, across the
    whole tenant, with sample affected device names.

.DESCRIPTION
    Route:          GET /api/conflicts/policy-conflicts
    Query params:   maxPoliciesScanned (default 50, safety cap on tenant-wide fan-out),
                    sampleDeviceCount (default 5), includeRaw
    Graph endpoint: GET /deviceManagement/configurationPolicies?$select=id,name
                    GET /deviceManagement/configurationPolicies/{id}/deviceStateSummary
                    GET /deviceManagement/configurationPolicies/{id}/deviceStates?$filter=state eq 'conflict' or state eq 'error'
    API version:    beta — configurationPolicies deviceStateSummary/deviceStates are beta-only
                    at time of writing; verify current status before relying on v1.0.
    Permission:     DeviceManagementConfiguration.Read.All
    Rate-limit note: this fans out one deviceStateSummary call per policy (bounded by
                    maxPoliciesScanned) plus one deviceStates call per policy that shows a
                    conflict/error count > 0. At the stated tenant scale (< 1,000 devices)
                    this is well within Graph throttling limits; if policy count grows large,
                    lower maxPoliciesScanned or add caching.
    Example response:
      { "query": "...", "count": 1, "items": [
          { "policyId": "...", "policyName": "Defender baseline", "conflictDeviceCount": 3,
            "errorDeviceCount": 0, "sampleDeviceNames": ["LAPTOP-01", "LAPTOP-02"] } ] }
#>

using namespace System.Net

param($Request, $TriggerMetadata)

$maxPoliciesScanned = [int]($Request.Query.maxPoliciesScanned ?? 50)
$sampleDeviceCount = [int]($Request.Query.sampleDeviceCount ?? 5)
$includeRaw = [bool]::Parse($Request.Query.includeRaw ?? 'false')

if ($maxPoliciesScanned -gt 200) {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 400 -Message "maxPoliciesScanned must be <= 200 (got $maxPoliciesScanned).")
    return
}

try {
    $policiesResult = Invoke-GraphRequest -Path '/deviceManagement/configurationPolicies' -ApiVersion 'beta' -Select 'id,name' -Top $maxPoliciesScanned -MaxPages 4
}
catch {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 502 -Message 'Graph request failed listing configuration policies.' -GraphError $_.TargetObject)
    return
}

$warnings = [System.Collections.Generic.List[string]]::new()
$warnings.AddRange(@($policiesResult.Warnings))
if ($policiesResult.Items.Count -gt $maxPoliciesScanned) {
    $warnings.Add("Only the first $maxPoliciesScanned policies were scanned for conflicts.")
}

$conflicted = [System.Collections.Generic.List[object]]::new()

foreach ($policy in ($policiesResult.Items | Select-Object -First $maxPoliciesScanned)) {
    try {
        $summaryResult = Invoke-GraphRequest -Path "/deviceManagement/configurationPolicies/$($policy.id)/deviceStateSummary" -ApiVersion 'beta'
    }
    catch {
        $warnings.Add("Could not read deviceStateSummary for policy $($policy.id) ($($policy.name)): $($_.Exception.Message)")
        continue
    }

    $summary = $summaryResult.SingleResult ?? $summaryResult.Items[0]
    $conflictCount = [int]($summary.conflictCount ?? 0)
    $errorCount = [int]($summary.errorDeviceCount ?? $summary.errorCount ?? 0)

    if ($conflictCount -eq 0 -and $errorCount -eq 0) {
        continue
    }

    $sampleNames = @()
    try {
        $statesResult = Invoke-GraphRequest -Path "/deviceManagement/configurationPolicies/$($policy.id)/deviceStates" -ApiVersion 'beta' `
            -Filter "state eq 'conflict' or state eq 'error'" -Top $sampleDeviceCount -MaxPages 1
        $sampleNames = @($statesResult.Items | Select-Object -First $sampleDeviceCount | ForEach-Object { $_.deviceDisplayName })
    }
    catch {
        $warnings.Add("Could not read deviceStates for policy $($policy.id) ($($policy.name)): $($_.Exception.Message)")
    }

    $conflicted.Add([pscustomobject]@{
            policyId            = $policy.id
            policyName          = $policy.name
            conflictDeviceCount = $conflictCount
            errorDeviceCount    = $errorCount
            sampleDeviceNames   = $sampleNames
        })
}

$response = ConvertTo-AgentResponse -Query "policy conflicts (scanned up to $maxPoliciesScanned policies)" -Items @($conflicted) -Warnings $warnings -IncludeRaw:$includeRaw -ApiVersionUsed 'beta'

Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Headers    = @{ 'Content-Type' = 'application/json' }
        Body       = ($response | ConvertTo-Json -Depth 20)
    })
