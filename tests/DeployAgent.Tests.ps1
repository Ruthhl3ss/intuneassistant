#Requires -Modules Pester

BeforeAll {
    $script:deployScript = "$PSScriptRoot/../scripts/deploy-agent.ps1"
    function az { }
    function yq { }
}

Describe 'Deploying an agent with project managed identity' {
    BeforeEach {
        $script:parameters = @{
            FunctionAppAudience = 'a72bb946-0000-4000-8000-e3a6a6b6f668'
            FunctionAppHostName = 'test-function.azurewebsites.net'
            ModelDeploymentName = 'gpt-4.1-mini'
            ProjectEndpoint = 'https://test-account.services.ai.azure.com/api/projects/test-project/'
        }
        $script:accountId = '/subscriptions/test-sub/resourceGroups/test-rg/providers/Microsoft.CognitiveServices/accounts/test-account'
        $script:connectionId = "$script:accountId/projects/test-project/connections/intune-assistant-api-test-project"
        $global:deployAgentTestState = @{
            connectionExitCode = 0
            accounts = @($script:accountId)
            httpBodies = @()
        }
        $global:createAgentStatusCode = 201
        Mock az {
            $global:LASTEXITCODE = 0
            switch ($args[0]) {
                'account' { 'test-token' }
                'resource' { ConvertTo-Json -InputObject $global:deployAgentTestState.accounts -Compress }
                'rest' {
                    $bodyArg = $args[[array]::IndexOf($args, '--body') + 1]
                    $global:deployAgentTestState.bodyFile = $bodyArg.Substring(1)
                    $global:deployAgentTestState.connectionBody = Get-Content -Raw -LiteralPath $global:deployAgentTestState.bodyFile | ConvertFrom-Json
                    $global:deployAgentTestState.connectionUrl = $args[[array]::IndexOf($args, '--url') + 1]
                    $global:LASTEXITCODE = $global:deployAgentTestState.connectionExitCode
                }
                default { throw "Unexpected az call: $args" }
            }
        }
        Mock yq { '{"openapi":"3.1.0","paths":{}}' }
        Mock Invoke-RestMethod {
            param($Uri, $Body)
            $global:deployAgentTestState.httpBodies += ,($Body | ConvertFrom-Json)
            @{ name = 'intune-assistant' }
        }
    }

    AfterAll {
        Remove-Variable -Name createAgentStatusCode -Scope Global -ErrorAction SilentlyContinue
        Remove-Variable -Name deployAgentTestState -Scope Global -ErrorAction SilentlyContinue
    }

    It 'creates the project connection and references it instead of account identity auth' {
        & $script:deployScript @script:parameters | ConvertFrom-Json | Out-Null
        $global:deployAgentTestState.connectionUrl | Should -Be "https://management.azure.com$($script:connectionId)?api-version=2025-06-01"
        $global:deployAgentTestState.connectionBody.properties.authType | Should -Be 'ProjectManagedIdentity'
        $global:deployAgentTestState.connectionBody.properties.category | Should -Be 'OpenAPI'
        $global:deployAgentTestState.connectionBody.properties.target | Should -Be 'https://test-function.azurewebsites.net'
        $global:deployAgentTestState.connectionBody.properties.audience | Should -Be $script:parameters.FunctionAppAudience
        $auth = $global:deployAgentTestState.httpBodies[0].definition.tools[0].openapi.auth
        $auth.type | Should -Be 'project_connection'
        $auth.security_scheme.project_connection_id | Should -Be $script:connectionId
        $auth.security_scheme.PSObject.Properties.Name | Should -Not -Contain 'audience'
        Test-Path -LiteralPath $global:deployAgentTestState.bodyFile | Should -BeFalse
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $Uri -eq 'https://test-account.services.ai.azure.com/api/projects/test-project/agents?api-version=v1'
        }
    }

    It 'uses distinct connection names for projects in the same account' {
        & $script:deployScript @script:parameters | Out-Null
        $firstConnectionId = $global:deployAgentTestState.httpBodies[0].definition.tools[0].openapi.auth.security_scheme.project_connection_id
        $script:parameters.ProjectEndpoint = 'https://test-account.services.ai.azure.com/api/projects/replacement-project'
        & $script:deployScript @script:parameters | Out-Null
        $secondConnectionId = $global:deployAgentTestState.httpBodies[1].definition.tools[0].openapi.auth.security_scheme.project_connection_id
        $secondConnectionId.Split('/')[-1] | Should -Not -Be $firstConnectionId.Split('/')[-1]
        $secondConnectionId | Should -Be "$script:accountId/projects/replacement-project/connections/intune-assistant-api-replacement-project"
        $global:deployAgentTestState.connectionUrl | Should -Be "https://management.azure.com${secondConnectionId}?api-version=2025-06-01"
    }

    It 'uses the connection when adding a version to an existing agent' {
        $global:createAgentStatusCode = 409
        & $script:deployScript @script:parameters | Out-Null
        $global:deployAgentTestState.httpBodies.Count | Should -Be 2
        $global:deployAgentTestState.httpBodies[1].definition.tools[0].openapi.auth.security_scheme.project_connection_id | Should -Be $script:connectionId
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $Uri -eq 'https://test-account.services.ai.azure.com/api/projects/test-project/agents/intune-assistant/versions?api-version=v1'
        }
    }

    It 'rejects an account endpoint before calling Azure' {
        $script:parameters.ProjectEndpoint = 'https://test-account.cognitiveservices.azure.com/'
        { & $script:deployScript @script:parameters } | Should -Throw '*ProjectEndpoint must be*'
        Should -Invoke az -Times 0 -Exactly
    }

    It 'rejects an Application ID URI as the Foundry connection audience' {
        $script:parameters.FunctionAppAudience = 'api://test-function'
        { & $script:deployScript @script:parameters } | Should -Throw
        Should -Invoke az -Times 0 -Exactly
    }

    It 'stops when the account cannot be found in the selected subscription' {
        $global:deployAgentTestState.accounts = @()
        { & $script:deployScript @script:parameters } | Should -Throw '*Select the correct subscription*'
        Should -Invoke Invoke-RestMethod -Times 0 -Exactly
    }

    It 'surfaces connection errors without deploying the agent and removes the temporary body' {
        $global:deployAgentTestState.connectionExitCode = 1
        { & $script:deployScript @script:parameters } | Should -Throw '*Failed to configure project managed identity authentication*'
        Should -Invoke Invoke-RestMethod -Times 0 -Exactly
        Test-Path -LiteralPath $global:deployAgentTestState.bodyFile | Should -BeFalse
    }
}
