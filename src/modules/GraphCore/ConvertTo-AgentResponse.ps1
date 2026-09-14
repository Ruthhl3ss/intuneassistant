# Normalises every function's output into a consistent, token-efficient JSON envelope
# for the LLM: { query, count, truncated, items[], warnings[], nextLink }.
# Trims Graph noise (@odata.* properties, null-heavy fields) and applies a curated
# property allow-list per entity unless -IncludeRaw is set.

$script:CuratedPropertySets = @{
    managedDevice           = @('id', 'deviceName', 'operatingSystem', 'osVersion', 'complianceState', 'ownerType', 'managementState', 'enrolledDateTime', 'lastSyncDateTime', 'userPrincipalName', 'serialNumber', 'model', 'manufacturer', 'azureADDeviceId')
    deviceConfiguration     = @('id', 'displayName', 'description', 'lastModifiedDateTime', '@odata.type')
    configurationPolicy     = @('id', 'name', 'description', 'platforms', 'technologies', 'lastModifiedDateTime', 'settingCount')
    deviceCompliancePolicy  = @('id', 'displayName', 'description', 'lastModifiedDateTime', '@odata.type')
    mobileApp                = @('id', 'displayName', 'publisher', 'appAvailability', 'publishingState', '@odata.type')
    group                    = @('id', 'displayName', 'mailNickname', 'securityEnabled', 'groupTypes')
    user                     = @('id', 'displayName', 'userPrincipalName', 'accountEnabled')
    windowsAutopilotDeviceIdentity = @('id', 'serialNumber', 'model', 'manufacturer', 'groupTag', 'enrollmentState', 'deploymentProfileAssignmentStatus')
}

function ConvertTo-AgentResponse {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Query,

        [Parameter()]
        [AllowNull()]
        [object[]]$Items = @(),

        [Parameter()]
        [bool]$Truncated = $false,

        [Parameter()]
        [string[]]$Warnings = @(),

        [Parameter()]
        [string]$EntityType,

        [Parameter()]
        [switch]$IncludeRaw,

        [Parameter()]
        [string]$NextLink,

        [Parameter()]
        [string]$ApiVersionUsed
    )

    $itemsArray = @($Items)

    $curated = if ($IncludeRaw -or -not $EntityType -or -not $script:CuratedPropertySets.ContainsKey($EntityType)) {
        $itemsArray | ForEach-Object { Remove-GraphNoiseProperties -InputObject $_ }
    }
    else {
        $allowList = $script:CuratedPropertySets[$EntityType]
        $itemsArray | ForEach-Object {
            $source = $_
            $curatedItem = [ordered]@{}
            foreach ($prop in $allowList) {
                if ($source.PSObject.Properties.Name -contains $prop) {
                    $curatedItem[$prop] = $source.$prop
                }
            }
            [pscustomobject]$curatedItem
        }
    }

    $envelope = [ordered]@{
        query          = $Query
        apiVersion     = $ApiVersionUsed
        count          = $curated.Count
        truncated      = [bool]$Truncated
        items          = @($curated)
        warnings       = @($Warnings)
        nextLink       = $NextLink
    }

    return [pscustomobject]$envelope
}

function Remove-GraphNoiseProperties {
    [CmdletBinding()]
    param(
        [Parameter(ValueFromPipeline)]
        [AllowNull()]
        [object]$InputObject
    )
    process {
        if ($null -eq $InputObject) { return }
        $clean = [ordered]@{}
        foreach ($p in $InputObject.PSObject.Properties) {
            if ($p.Name -in @('@odata.context', '@odata.etag', '@odata.type')) { continue }
            if ($null -eq $p.Value) { continue }
            $clean[$p.Name] = $p.Value
        }
        [pscustomobject]$clean
    }
}
