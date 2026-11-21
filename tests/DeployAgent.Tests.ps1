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
            firstStorePage = @{ data = @(); has_more = $false }
            secondStorePage = @{ data = @(); has_more = $false }
            storeStatus = @{
                status = 'completed'
                file_counts = @{ total = 1; completed = 1; failed = 0; cancelled = 0 }
            }
            fileStatus = @{ status = 'completed' }
            pendingPolls = 0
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
        Mock Start-Sleep { }
        Mock Invoke-RestMethod {
            param($Uri, $Body, $Method, $Form)
            if ($Uri -match '/openai/v1/vector_stores\?') {
                if ($Uri -match '&after=') {
                    return $global:deployAgentTestState.secondStorePage
                }
                return $global:deployAgentTestState.firstStorePage
            }
            if ($Uri -match '/openai/v1/files$') {
                $global:deployAgentTestState.uploadForm = $Form
                return @{ id = 'file-knowledge' }
            }
            if ($Uri -match '/openai/v1/vector_stores$' -and $Method -eq 'Post') {
                $global:deployAgentTestState.storeBody = $Body | ConvertFrom-Json
                return @{ id = 'vs-knowledge' }
            }
            if ($Uri -match '/openai/v1/vector_stores/[^/]+/files/[^/]+$') {
                return $global:deployAgentTestState.fileStatus
            }
            if ($Uri -match '/openai/v1/vector_stores/[^/]+$') {
                if ($global:deployAgentTestState.pendingPolls -gt 0) {
                    $global:deployAgentTestState.pendingPolls--
                    return @{ status = 'in_progress'; file_counts = @{ failed = 0; cancelled = 0 } }
                }
                return $global:deployAgentTestState.storeStatus
            }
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
        $global:deployAgentTestState.httpBodies[0].definition.tools.Count | Should -Be 1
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

    It 'stores temperature only when supplied, including zero' {
        & $script:deployScript @script:parameters | Out-Null
        $global:deployAgentTestState.httpBodies[0].definition.PSObject.Properties.Name | Should -Not -Contain 'temperature'
        & $script:deployScript @script:parameters -Temperature 0 | Out-Null
        $global:deployAgentTestState.httpBodies[1].definition.temperature | Should -Be 0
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

    It 'rejects a missing knowledge file before contacting Azure' {
        $script:parameters.KnowledgeFilePath = Join-Path $TestDrive 'missing.pdf'
        { & $script:deployScript @script:parameters } | Should -Throw '*Failed to read knowledge file*'
        Should -Invoke az -Times 0 -Exactly
    }

    Context 'with a knowledge file' {
        BeforeEach {
            $script:parameters.KnowledgeFilePath = Join-Path $TestDrive 'benchmark.pdf'
            Set-Content -LiteralPath $script:parameters.KnowledgeFilePath -Value 'Test knowledge file'
            $script:knowledgeHash = (Get-FileHash -LiteralPath $script:parameters.KnowledgeFilePath -Algorithm SHA256).Hash.ToLowerInvariant()
        }

        It 'uploads and indexes the file before attaching file search alongside OpenAPI' {
            $global:deployAgentTestState.pendingPolls = 1
            & $script:deployScript @script:parameters | Out-Null

            $global:deployAgentTestState.uploadForm.purpose | Should -Be 'assistants'
            $global:deployAgentTestState.uploadForm.file.FullName | Should -Be $script:parameters.KnowledgeFilePath
            $global:deployAgentTestState.storeBody.file_ids[0] | Should -Be 'file-knowledge'
            $global:deployAgentTestState.storeBody.metadata.source_sha256 | Should -Be $script:knowledgeHash
            $tools = $global:deployAgentTestState.httpBodies[0].definition.tools
            $tools.Count | Should -Be 2
            $tools[0].type | Should -Be 'openapi'
            $tools[1].type | Should -Be 'file_search'
            $tools[1].vector_store_ids[0] | Should -Be 'vs-knowledge'
            Should -Invoke Start-Sleep -Times 1 -Exactly
        }

        It 'reuses a matching indexed store found on a later page without uploading again' {
            $global:deployAgentTestState.firstStorePage = @{ data = @(); has_more = $true; last_id = 'vs-first-page' }
            $global:deployAgentTestState.secondStorePage = @{
                data = @(@{
                    id = 'vs-existing'
                    status = 'completed'
                    metadata = @{
                        managed_by = 'intune-assistant-deploy'
                        agent_name = 'intune-assistant'
                        source_sha256 = $script:knowledgeHash
                        file_id = 'file-existing'
                    }
                })
                has_more = $false
            }
            & $script:deployScript @script:parameters | Out-Null

            $global:deployAgentTestState.httpBodies[0].definition.tools[1].vector_store_ids[0] | Should -Be 'vs-existing'
            Should -Invoke Invoke-RestMethod -Times 0 -Exactly -ParameterFilter {
                $Uri -eq 'https://test-account.services.ai.azure.com/api/projects/test-project/openai/v1/files'
            }
        }

        It 'uploads a changed file instead of reusing a store for different contents' {
            $global:deployAgentTestState.firstStorePage = @{
                data = @(@{
                    id = 'vs-old'
                    status = 'completed'
                    metadata = @{
                        managed_by = 'intune-assistant-deploy'
                        agent_name = 'intune-assistant'
                        source_sha256 = 'different-hash'
                        file_id = 'file-old'
                    }
                })
                has_more = $false
            }
            & $script:deployScript @script:parameters | Out-Null

            $global:deployAgentTestState.storeBody.metadata.source_sha256 | Should -Be $script:knowledgeHash
            $global:deployAgentTestState.httpBodies[0].definition.tools[1].vector_store_ids[0] | Should -Be 'vs-knowledge'
        }

        It 'attaches file search when creating a new version of an existing agent' {
            $global:createAgentStatusCode = 409
            & $script:deployScript @script:parameters | Out-Null

            $global:deployAgentTestState.httpBodies.Count | Should -Be 2
            $global:deployAgentTestState.httpBodies[1].definition.tools[1].vector_store_ids[0] | Should -Be 'vs-knowledge'
        }

        It 'reports indexing failures without creating an agent version' {
            $global:deployAgentTestState.storeStatus = @{
                status = 'completed'
                file_counts = @{ total = 1; completed = 0; failed = 1; cancelled = 0 }
            }
            $global:deployAgentTestState.fileStatus = @{
                status = 'failed'
                last_error = @{ message = 'Cannot parse the PDF' }
            }
            { & $script:deployScript @script:parameters } | Should -Throw '*Cannot parse the PDF*'
            $global:deployAgentTestState.httpBodies.Count | Should -Be 0
        }
    }
}
