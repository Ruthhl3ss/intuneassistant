# Single choke point for every Microsoft Graph call made by this Function App.
# Handles: v1.0/beta endpoint selection, paging (@odata.nextLink), throttling (429/5xx with
# Retry-After + exponential backoff and jitter), OData query parameter passthrough,
# a per-call client-request-id for correlation, and structured (non-leaking) error objects.

function Invoke-GraphRequest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path, # e.g. '/deviceManagement/managedDevices' or a full URL (used as-is when following nextLink)

        [Parameter()]
        [ValidateSet('v1.0', 'beta')]
        [string]$ApiVersion = 'v1.0',

        [Parameter()]
        [ValidateSet('GET', 'POST')]
        [string]$Method = 'GET',

        [Parameter()]
        [hashtable]$Body,

        [Parameter()]
        [string]$Select,

        [Parameter()]
        [string]$Filter,

        [Parameter()]
        [string]$Expand,

        [Parameter()]
        [string]$OrderBy,

        [Parameter()]
        [int]$Top,

        [Parameter()]
        [switch]$ConsistencyLevelEventual, # required for $count / advanced $filter on some directory queries

        [Parameter()]
        [switch]$FollowPaging = $true,

        [Parameter()]
        [int]$MaxPages = 20,

        [Parameter()]
        [int]$MaxRetries = 5
    )

    $baseUrl = if ($ApiVersion -eq 'beta') { $env:GRAPH_API_BASE_BETA } else { $env:GRAPH_API_BASE_V1 }
    if (-not $baseUrl) {
        $baseUrl = if ($ApiVersion -eq 'beta') { 'https://graph.microsoft.com/beta' } else { 'https://graph.microsoft.com/v1.0' }
    }

    $isFullUrl = $Path -match '^https?://'
    $url = if ($isFullUrl) { $Path } else { "$baseUrl$Path" }

    if (-not $isFullUrl) {
        $queryParts = [System.Collections.Generic.List[string]]::new()
        if ($Select) { $queryParts.Add("`$select=$([Uri]::EscapeDataString($Select))") }
        if ($Filter) { $queryParts.Add("`$filter=$([Uri]::EscapeDataString($Filter))") }
        if ($Expand) { $queryParts.Add("`$expand=$([Uri]::EscapeDataString($Expand))") }
        if ($OrderBy) { $queryParts.Add("`$orderby=$([Uri]::EscapeDataString($OrderBy))") }
        if ($Top) { $queryParts.Add("`$top=$Top") }
        if ($ConsistencyLevelEventual) { $queryParts.Add('$count=true') }

        if ($queryParts.Count -gt 0) {
            $separator = if ($url.Contains('?')) { '&' } else { '?' }
            $url = "$url$separator$($queryParts -join '&')"
        }
    }

    $allItems = [System.Collections.Generic.List[object]]::new()
    $pagesFetched = 0
    $truncated = $false
    $warnings = [System.Collections.Generic.List[string]]::new()
    $currentUrl = $url
    $singleResult = $null

    while ($currentUrl) {
        $clientRequestId = [guid]::NewGuid().ToString()
        $token = Get-GraphToken
        $headers = @{
            'Authorization'     = "Bearer $token"
            'client-request-id' = $clientRequestId
            'Accept'            = 'application/json'
        }
        if ($ConsistencyLevelEventual) {
            $headers['ConsistencyLevel'] = 'eventual'
        }

        $attempt = 0
        $response = $null

        while ($true) {
            $attempt++
            try {
                $invokeParams = @{
                    Uri             = $currentUrl
                    Headers         = $headers
                    Method          = $Method
                    ErrorAction     = 'Stop'
                    UseBasicParsing = $true
                }
                if ($Method -eq 'POST' -and $Body) {
                    $invokeParams['Body'] = ($Body | ConvertTo-Json -Depth 20)
                    $invokeParams['ContentType'] = 'application/json'
                }

                $webResponse = Invoke-WebRequest @invokeParams
                $response = $webResponse.Content | ConvertFrom-Json -Depth 50
                break
            }
            catch {
                $errorRecord = $_
                $statusCode = $null
                $retryAfterSeconds = $null

                if ($errorRecord.Exception.Response) {
                    $statusCode = [int]$errorRecord.Exception.Response.StatusCode
                    $retryAfterHeader = $errorRecord.Exception.Response.Headers['Retry-After']
                    if ($retryAfterHeader) { $retryAfterSeconds = [int]$retryAfterHeader }
                }

                $isThrottleOrTransient = $statusCode -eq 429 -or ($statusCode -ge 500 -and $statusCode -le 599)

                if ($isThrottleOrTransient -and $attempt -le $MaxRetries) {
                    $delaySeconds = if ($retryAfterSeconds) {
                        $retryAfterSeconds
                    }
                    else {
                        $base = [Math]::Pow(2, $attempt)
                        $jitter = Get-Random -Minimum 0.0 -Maximum 1.0
                        [Math]::Min(30, $base + $jitter)
                    }
                    Write-Warning "Graph request throttled/transient error (status $statusCode), attempt $attempt/$MaxRetries, retrying in $delaySeconds s. client-request-id=$clientRequestId"
                    Start-Sleep -Seconds $delaySeconds
                    continue
                }

                # Build a structured, non-leaking error object and stop.
                $graphErrorBody = $null
                try {
                    $rawErrorContent = $null
                    if ($errorRecord.ErrorDetails -and $errorRecord.ErrorDetails.Message) {
                        $rawErrorContent = $errorRecord.ErrorDetails.Message
                    }
                    if ($rawErrorContent) {
                        $graphErrorBody = $rawErrorContent | ConvertFrom-Json -ErrorAction Stop
                    }
                }
                catch {
                    $graphErrorBody = $null
                }

                $structuredError = [pscustomobject]@{
                    statusCode      = $statusCode
                    graphErrorCode  = $graphErrorBody.error.code
                    graphMessage    = $graphErrorBody.error.message
                    requestId       = $graphErrorBody.error.innerError.'request-id'
                    clientRequestId = $clientRequestId
                    url             = $currentUrl -replace '(\$filter=)[^&]*', '$1<redacted>'
                }

                throw [System.Management.Automation.ErrorRecord]::new(
                    [System.Exception]::new("Graph request failed: status=$statusCode code=$($structuredError.graphErrorCode) message=$($structuredError.graphMessage) client-request-id=$clientRequestId"),
                    'GraphRequestFailed',
                    [System.Management.Automation.ErrorCategory]::InvalidOperation,
                    $structuredError
                )
            }
        }

        $pagesFetched++

        if ($Method -eq 'POST' -and -not $response.value) {
            # Many Graph action/report endpoints return a single object, not a collection.
            $singleResult = $response
            $currentUrl = $null
            break
        }

        if ($null -ne $response.value) {
            $allItems.AddRange(@($response.value))
        }
        else {
            $allItems.Add($response)
        }

        $nextLink = $response.'@odata.nextLink'
        if ($FollowPaging -and $nextLink) {
            if ($pagesFetched -ge $MaxPages) {
                $truncated = $true
                $warnings.Add("Result truncated at MaxPages=$MaxPages; more data was available via @odata.nextLink.")
                $currentUrl = $null
            }
            else {
                $currentUrl = $nextLink
            }
        }
        else {
            $currentUrl = $null
        }
    }

    return [pscustomobject]@{
        Items        = $allItems
        SingleResult = $singleResult
        Truncated    = $truncated
        Warnings     = $warnings
        PagesFetched = $pagesFetched
    }
}
