# Builds a consistent HttpResponseContext for error conditions. Never includes the raw
# bearer token or full .NET exception text — only a safe, structured summary.

function New-ErrorResponse {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [int]$StatusCode,

        [Parameter(Mandatory)]
        [string]$Message,

        [Parameter()]
        [object]$GraphError # the structured error object thrown by Invoke-GraphRequest, if any
    )

    $body = [ordered]@{
        error = [ordered]@{
            message = $Message
        }
    }

    if ($GraphError) {
        $body.error['graphStatusCode'] = $GraphError.statusCode
        $body.error['graphErrorCode'] = $GraphError.graphErrorCode
        $body.error['clientRequestId'] = $GraphError.clientRequestId
    }

    return [HttpResponseContext]@{
        StatusCode = $StatusCode
        Headers    = @{ 'Content-Type' = 'application/json' }
        Body       = ($body | ConvertTo-Json -Depth 10)
    }
}
