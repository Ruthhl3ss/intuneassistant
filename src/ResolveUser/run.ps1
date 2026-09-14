<#
.SYNOPSIS
    Resolves a user by exact UPN or a display name search.

.DESCRIPTION
    Route:          GET /api/directory/users/resolve?upn=... | ?displayName=...
    Graph endpoint: GET /users?$filter=userPrincipalName eq '{upn}'
                    GET /users?$filter=startswith(displayName,'{displayName}')
    API version:    v1.0
    Permission:     User.Read.All
    Example response:
      { "query": "...", "count": 1, "items": [ { "id": "...", "displayName": "Jane Doe", "userPrincipalName": "jane@contoso.com" } ] }
#>

using namespace System.Net

param($Request, $TriggerMetadata)

$upn = $Request.Query.upn
$displayName = $Request.Query.displayName

if (-not $upn -and -not $displayName) {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 400 -Message 'Provide either upn or displayName.')
    return
}

$filter = if ($upn) { "userPrincipalName eq '$upn'" } else { "startswith(displayName,'$displayName')" }

try {
    $result = Invoke-GraphRequest -Path '/users' -ApiVersion 'v1.0' -Filter $filter -Select 'id,displayName,userPrincipalName,accountEnabled' -Top 25 -MaxPages 2
}
catch {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 502 -Message 'Graph request failed.' -GraphError $_.TargetObject)
    return
}

$response = ConvertTo-AgentResponse -Query "resolve user (upn=$upn, displayName=$displayName)" -Items $result.Items -Truncated $result.Truncated -Warnings $result.Warnings -EntityType 'user' -ApiVersionUsed 'v1.0'

Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Headers    = @{ 'Content-Type' = 'application/json' }
        Body       = ($response | ConvertTo-Json -Depth 10)
    })
