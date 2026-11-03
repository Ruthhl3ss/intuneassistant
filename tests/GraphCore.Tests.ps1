#Requires -Modules Pester

<#
Unit tests for the GraphCore shared module. Run with:
    Invoke-Pester ./tests/GraphCore.Tests.ps1 -Output Detailed

These tests cover the pure-logic parts of GraphCore (envelope shaping, error structuring)
by mocking Invoke-WebRequest/Invoke-RestMethod — they do not call live Microsoft Graph.
Live-tenant behavior is covered by tests/MANUAL_TEST_MATRIX.md.
#>

BeforeAll {
    . "$PSScriptRoot/../src/modules/GraphCore/Get-GraphToken.ps1"
    . "$PSScriptRoot/../src/modules/GraphCore/Invoke-GraphRequest.ps1"
    . "$PSScriptRoot/../src/modules/GraphCore/ConvertTo-AgentResponse.ps1"

    Mock Get-GraphToken { return 'fake-token' }
}

Describe 'ConvertTo-AgentResponse' {
    It 'formats Settings Catalog policies without profile script-scoped state' {
        $script:CuratedPropertySets = $null
        $result = ConvertTo-AgentResponse -Query 'configuration policies' -EntityType 'configurationPolicy' -Items @(
            [pscustomobject]@{ id = 'policy-1'; name = 'Settings Catalog policy'; settingCount = 3 }
        )

        $result.count | Should -Be 1
        $result.items[0].id | Should -Be 'policy-1'
        $result.items[0].name | Should -Be 'Settings Catalog policy'
        $result.items[0].settingCount | Should -Be 3
    }

    It 'serializes an empty collection as an empty array, not a null item' {
        foreach ($items in @(@(), $null)) {
            $result = ConvertTo-AgentResponse -Query 'configuration policies' -EntityType 'configurationPolicy' -Items $items
            $result.count | Should -Be 0
            $result.items.Count | Should -Be 0
            ($result | ConvertTo-Json -Compress) | Should -Match '"items":\[\]'
        }
    }

    It 'curates managedDevice properties and drops nulls' {
        $items = @(
            [pscustomobject]@{
                id                = 'dev-1'
                deviceName        = 'LAPTOP-01'
                complianceState   = 'compliant'
                notInAllowList    = 'should be dropped'
                userPrincipalName = $null
            }
        )

        $result = ConvertTo-AgentResponse -Query 'test' -Items $items -EntityType 'managedDevice'

        $result.count | Should -Be 1
        $result.items[0].id | Should -Be 'dev-1'
        $result.items[0].deviceName | Should -Be 'LAPTOP-01'
        $result.items[0].PSObject.Properties.Name | Should -Not -Contain 'notInAllowList'
    }

    It 'passes through all properties when -IncludeRaw is set' {
        $items = @([pscustomobject]@{ id = 'dev-1'; customField = 'value'; '@odata.context' = 'noise' })

        $result = ConvertTo-AgentResponse -Query 'test' -Items $items -EntityType 'managedDevice' -IncludeRaw

        $result.items[0].PSObject.Properties.Name | Should -Contain 'customField'
        $result.items[0].PSObject.Properties.Name | Should -Not -Contain '@odata.context'
    }

    It 'reports truncated and warnings correctly' {
        $result = ConvertTo-AgentResponse -Query 'test' -Items @() -Truncated $true -Warnings @('too many pages')

        $result.truncated | Should -BeTrue
        $result.warnings | Should -Contain 'too many pages'
        $result.count | Should -Be 0
    }
}

Describe 'Invoke-GraphRequest query building' {
    It 'builds $select/$filter/$top query string and returns items on a single page' {
        Mock Invoke-WebRequest {
            param($Uri, $Headers, $Method, $UseBasicParsing)
            $script:CapturedUri = $Uri
            $body = @{ value = @(@{ id = '1' }, @{ id = '2' }) } | ConvertTo-Json
            return [pscustomobject]@{ Content = $body }
        }

        $env:GRAPH_API_BASE_V1 = 'https://graph.microsoft.com/v1.0'
        $result = Invoke-GraphRequest -Path '/deviceManagement/managedDevices' -ApiVersion 'v1.0' `
            -Select 'id,deviceName' -Filter "complianceState eq 'compliant'" -Top 10

        $result.Items.Count | Should -Be 2
        $script:CapturedUri | Should -Match '\$select=id%2CdeviceName'
        $script:CapturedUri | Should -Match '\$top=10'
    }

    It 'follows @odata.nextLink until MaxPages is reached and sets Truncated' {
        $script:CallCount = 0
        Mock Invoke-WebRequest {
            $script:CallCount++
            $body = @{ value = @(@{ id = "$script:CallCount" }); '@odata.nextLink' = 'https://graph.microsoft.com/v1.0/next' } | ConvertTo-Json
            return [pscustomobject]@{ Content = $body }
        }

        $result = Invoke-GraphRequest -Path '/deviceManagement/managedDevices' -ApiVersion 'v1.0' -MaxPages 3

        $result.PagesFetched | Should -Be 3
        $result.Truncated | Should -BeTrue
        $result.Items.Count | Should -Be 3
    }

    It 'retries on 429 honouring Retry-After then succeeds' {
        $script:Attempt = 0
        Mock Invoke-WebRequest {
            $script:Attempt++
            if ($script:Attempt -lt 2) {
                $exception = [System.Net.WebException]::new('Too Many Requests')
                $errorRecord = [System.Management.Automation.ErrorRecord]::new($exception, 'Throttled', 'InvalidOperation', $null)
                $errorRecord.Exception | Add-Member -MemberType NoteProperty -Name Response -Value ([pscustomobject]@{
                        StatusCode = 429
                        Headers    = @{ 'Retry-After' = '0' }
                    }) -Force
                throw $errorRecord
            }
            $body = @{ value = @(@{ id = 'ok' }) } | ConvertTo-Json
            return [pscustomobject]@{ Content = $body }
        }
        Mock Start-Sleep { }

        $result = Invoke-GraphRequest -Path '/deviceManagement/managedDevices' -ApiVersion 'v1.0' -MaxRetries 3

        $result.Items.Count | Should -Be 1
        $script:Attempt | Should -Be 2
    }
}
