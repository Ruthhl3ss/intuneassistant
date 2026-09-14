<#
.SYNOPSIS
    Liveness probe. Confirms the Function App is running and can obtain a managed identity token.

.DESCRIPTION
    Route:          GET /api/meta/health
    Auth:           anonymous at the Functions layer; fronted by Easy Auth in Azure (see
                    docs/ARCHITECTURE.md). Returns no tenant data — safe to expose broadly.
    Graph endpoint: none for the base check; attempts Get-GraphToken to prove managed
                    identity token acquisition works, but does not call Graph itself.
    API version:    n/a
    Permission:     none
    Example response:
      { "status": "healthy", "version": "1.0.0", "tokenAcquisition": "ok", "timestampUtc": "..." }
#>

using namespace System.Net

param($Request, $TriggerMetadata)

$tokenStatus = 'ok'
try {
    Get-GraphToken | Out-Null
}
catch {
    $tokenStatus = 'failed'
}

$body = [ordered]@{
    status           = 'healthy'
    version          = '1.0.0'
    tokenAcquisition = $tokenStatus
    timestampUtc     = (Get-Date).ToUniversalTime().ToString('o')
}

Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Headers    = @{ 'Content-Type' = 'application/json' }
        Body       = ($body | ConvertTo-Json -Depth 5)
    })
