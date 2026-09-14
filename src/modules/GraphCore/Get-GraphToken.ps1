# Acquires and caches a Microsoft Graph access token for the Function App's own
# system-assigned managed identity. No Az.*/Microsoft.Graph.* SDK — raw REST against
# the App Service/Functions managed identity endpoint (IDENTITY_ENDPOINT/IDENTITY_HEADER).
# Reference: https://learn.microsoft.com/en-us/azure/app-service/overview-managed-identity#rest-protocol-examples
#
# Local development: App Service's IDENTITY_ENDPOINT is not present outside Azure. In that
# case this function falls back to Azure CLI login (`az account get-access-token`), which
# must be run interactively as a user/principal that has been granted the same Graph
# application permissions for testing, or as a service principal with a federated
# credential. This is documented in docs/README.md "Local development".

$script:GraphTokenCache = $null

function Get-GraphToken {
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateSet('https://graph.microsoft.com/')]
        [string]$Resource = 'https://graph.microsoft.com/'
    )

    $now = [DateTimeOffset]::UtcNow

    if ($script:GraphTokenCache -and $script:GraphTokenCache.ExpiresOn -gt $now.AddMinutes(5)) {
        return $script:GraphTokenCache.AccessToken
    }

    $identityEndpoint = $env:IDENTITY_ENDPOINT
    $identityHeader = $env:IDENTITY_HEADER

    if ($identityEndpoint -and $identityHeader) {
        $uri = "{0}?resource={1}&api-version=2019-08-01" -f $identityEndpoint, [Uri]::EscapeDataString($Resource)
        $headers = @{ 'X-IDENTITY-HEADER' = $identityHeader }

        try {
            $response = Invoke-RestMethod -Uri $uri -Headers $headers -Method Get -ErrorAction Stop
        }
        catch {
            throw "Failed to acquire managed identity token from IDENTITY_ENDPOINT: $($_.Exception.Message)"
        }

        $expiresOn = [DateTimeOffset]::FromUnixTimeSeconds([long]$response.expires_on)
        $script:GraphTokenCache = [pscustomobject]@{
            AccessToken = $response.access_token
            ExpiresOn   = $expiresOn
        }
        return $script:GraphTokenCache.AccessToken
    }

    # Local development fallback: Azure CLI login. Requires `az login` with an account
    # that holds (or can be delegated) the Graph application permissions this app needs,
    # or more realistically, delegated/admin-consented permissions for interactive testing.
    Write-Warning 'IDENTITY_ENDPOINT not present — falling back to Azure CLI token for local development.'
    try {
        $cliToken = az account get-access-token --resource $Resource --query accessToken -o tsv 2>$null
    }
    catch {
        throw 'No managed identity available and Azure CLI token acquisition failed. Run `az login` for local development, or deploy to Azure where IDENTITY_ENDPOINT is provided.'
    }

    if (-not $cliToken) {
        throw 'No managed identity available and Azure CLI returned no token. Run `az login` for local development.'
    }

    $script:GraphTokenCache = [pscustomobject]@{
        AccessToken = $cliToken
        ExpiresOn   = $now.AddMinutes(55) # az cli does not report expiry here; assume a conservative default AAD token lifetime
    }
    return $script:GraphTokenCache.AccessToken
}
