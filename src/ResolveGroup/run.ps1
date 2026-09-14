<#
.SYNOPSIS
    Resolves a group by ID or a display name search, with transitive membership count.

.DESCRIPTION
    Route:          GET /api/directory/groups/resolve?id=... | ?displayName=...
    Graph endpoint: GET /groups/{id}
                    GET /groups?$filter=startswith(displayName,'{displayName}')
                    GET /groups/{id}/transitiveMembers/$count  (ConsistencyLevel: eventual)
    API version:    v1.0
    Permission:     Group.Read.All
    Example response:
      { "query": "...", "count": 1, "items": [ { "id": "...", "displayName": "Finance Laptops", "transitiveMemberCount": 42 } ] }
#>

using namespace System.Net

param($Request, $TriggerMetadata)

$id = $Request.Query.id
$displayName = $Request.Query.displayName

if (-not $id -and -not $displayName) {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 400 -Message 'Provide either id or displayName.')
    return
}

try {
    if ($id) {
        if (-not [guid]::TryParse($id, [ref][guid]::Empty)) {
            Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 400 -Message "id must be a valid GUID, got '$id'.")
            return
        }
        $result = Invoke-GraphRequest -Path "/groups/$id" -ApiVersion 'v1.0' -Select 'id,displayName,mailNickname,securityEnabled,groupTypes'
    }
    else {
        $result = Invoke-GraphRequest -Path '/groups' -ApiVersion 'v1.0' -Filter "startswith(displayName,'$displayName')" -Select 'id,displayName,mailNickname,securityEnabled,groupTypes' -Top 25 -MaxPages 2
    }
}
catch {
    Push-OutputBinding -Name Response -Value (New-ErrorResponse -StatusCode 502 -Message 'Graph request failed.' -GraphError $_.TargetObject)
    return
}

$groupsWithCounts = foreach ($group in $result.Items) {
    $memberCount = $null
    try {
        $countResult = Invoke-GraphRequest -Path "/groups/$($group.id)/transitiveMembers/`$count" -ApiVersion 'v1.0' -ConsistencyLevelEventual
        $memberCount = [int]($countResult.SingleResult ?? $countResult.Items[0])
    }
    catch {
        # count endpoint returns a raw integer body which ConvertFrom-Json may reject; leave null rather than fail the whole call
    }
    [pscustomobject]@{
        id                     = $group.id
        displayName            = $group.displayName
        mailNickname           = $group.mailNickname
        securityEnabled        = $group.securityEnabled
        groupTypes             = $group.groupTypes
        transitiveMemberCount  = $memberCount
    }
}

$response = ConvertTo-AgentResponse -Query "resolve group (id=$id, displayName=$displayName)" -Items @($groupsWithCounts) -Truncated $result.Truncated -Warnings $result.Warnings -IncludeRaw -ApiVersionUsed 'v1.0'

Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Headers    = @{ 'Content-Type' = 'application/json' }
        Body       = ($response | ConvertTo-Json -Depth 10)
    })
