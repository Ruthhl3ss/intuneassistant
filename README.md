# Intune Assistant

A read-only Microsoft Intune assistant: a PowerShell Azure Function App that queries
Microsoft Graph via raw REST, exposed to a Microsoft Foundry agent as an OpenAPI tool,
driven from the Foundry playground.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full design and decisions,
[docs/PERMISSIONS.md](docs/PERMISSIONS.md) for the permission model,
[docs/SECURITY.md](docs/SECURITY.md) for the threat model, and
[docs/AGENT.md](docs/AGENT.md) for the agent's system instructions and example prompts.

## Architecture

```mermaid
flowchart TD
    U[You — Foundry playground] -->|Entra sign-in| FP[Foundry project]
    FP -->|OpenAPI tool call, MI auth<br/>aud=Function App client ID| FA[Function App<br/>Easy Auth + PowerShell 7.6]
    FP -->|file search| VS[Foundry vector store<br/>CIS benchmark PDF]
    FA -->|MI token via IDENTITY_ENDPOINT| MG[Microsoft Graph]
    MG -->|read-only app roles| ID[Intune / Entra data]
    FA -.->|traces/logs| AI[Application Insights]
```

## Repository layout

```
/src/<FunctionName>/       one folder per HTTP-triggered function (function.json + run.ps1) —
                           must sit directly under /src, one level deep, for the PowerShell
                           "Custom" worker's folder-based discovery to find it
/src/modules/GraphCore/    shared helpers: Get-GraphToken, Invoke-GraphRequest, ConvertTo-AgentResponse, New-ErrorResponse
/src/profile.ps1           dot-sources GraphCore at cold start
/src/host.json
/src/requirements.psd1
/infra/main.bicep          subscription-scope orchestrator
/infra/main.bicepparam
/infra/bicepconfig.json    enables the Microsoft Graph Bicep extension
/infra/modules/*.bicep     one resource type per module
/openapi/intune-tools.yaml OpenAPI 3.1 tool spec consumed by the Foundry agent
/scripts/deploy-agent.ps1  creates/updates the Foundry agent (not ARM-deployable, see docs/ARCHITECTURE.md)
/scripts/test-agent-consistency.ps1  repeats a prompt against an agent version (optional temperature)
/docs/
/tests/
```

## Prerequisites

- Azure subscription with rights to create resource groups, App Service, Storage,
  Cognitive Services (Foundry), and Entra app registrations/service principals.
- The deploying principal needs, beyond subscription Contributor: Graph application
  permissions `AppRoleAssignment.ReadWrite.All` and `Application.Read.All`, admin-consented
  (see docs/PERMISSIONS.md).
- Azure CLI (`az`) ≥ 2.60, Bicep CLI ≥ 0.30 (`az bicep upgrade`), Azure Functions Core
  Tools ≥ 4.x, PowerShell 7.6.
- `yq` — only needed to run `scripts/deploy-agent.ps1` (it converts the OpenAPI YAML spec
  to JSON for the Foundry agents API): `brew install yq` on macOS, or download the binary
  for your platform from https://github.com/mikefarah/yq/releases/latest and put it on
  `PATH` (e.g. `yq_linux_amd64` → `/usr/local/bin/yq`, `chmod +x`).
- GitHub repository with OIDC federated credential configured for
  `.github/workflows/deploy.yml` (see that file for the federated credential subject).

## Deployment

1. Fill in `infra/main.bicepparam`: replace `<OWNER_EMAIL>`, review `environmentName`/`location`, and set `resourceSuffix` (3-6 lowercase letters/digits) so resource names are unique.
2. Select the subscription:
   ```powershell
   az account set --subscription <SUBSCRIPTION_ID>
   ```
3. Preview:
   ```powershell
   az deployment sub what-if `
     --location westeurope `
     --template-file infra/main.bicep `
     --parameters infra/main.bicepparam
   ```
4. Deploy:
   ```powershell
   az deployment sub create `
     --location westeurope `
     --template-file infra/main.bicep `
     --parameters infra/main.bicepparam `
     --name "intuneassistant-$(Get-Date -Format 'yyyyMMddHHmmss')"
   ```
   This does **not** use deployment stacks (`az stack sub create`) — see
   docs/ARCHITECTURE.md for why. If it fails on the Graph app-role-assignment or
   app-registration module with a "principal/service principal not found" error, re-run
   the same command; this is the documented Entra propagation delay and the deployment is
   idempotent.
5. Deploy the function code:
   ```powershell
   Push-Location src
   try { func azure functionapp publish <functionAppName-from-deployment-output> }
   finally { Pop-Location }
   ```
6. Create the agent (reads the Bicep deployment outputs):
   ```powershell
   az deployment sub show --name <deployment-name> --query properties.outputs --output json
   ./scripts/deploy-agent.ps1 `
     -FunctionAppAudience "<functionAppClientId>" `
     -FunctionAppHostName "<functionAppDefaultHostName>" `
     -KnowledgeFilePath "./docs/CIS_Microsoft_Intune_for_Windows_11_Benchmark_v4.0.0.pdf" `
     -ModelDeploymentName "<foundryModelDeploymentName>" `
     -ProjectEndpoint "<foundryProjectEndpoint>" `
     -Verbose
   ```
   The script writes its progress to the verbose stream (hence `-Verbose`) and outputs the
   created agent or agent version as JSON. Optional parameters are `-AgentName`
   (default `intune-assistant`), `-ApiVersion` (default `v1`), `-OpenApiSpecPath`
   (default `openapi/intune-tools.yaml`), `-KnowledgeFilePath` and `-Temperature` (0-2;
   omitted uses the model default). Re-running it against an
   existing agent creates a new agent version.

   For CIS knowledge, supply your own licensed local PDF at the path above (or change the
   path). The script uploads it to the Foundry project, waits for indexing, and adds a
   file-search tool. Pass `-KnowledgeFilePath` on every agent deployment that should retain
   knowledge; omitting it creates an OpenAPI-only version. An unchanged file is reused;
   a changed file creates a new store. Older stores and uploaded files are not automatically
   deleted because older agent versions may reference them. Failed stores are retained for
   troubleshooting; resolve the indexing error and delete the failed store before retrying
   the unchanged file. Deleting the local PDF does not delete the Foundry copy. Project
   access controls apply to the uploaded document, and file search/storage can incur
   [additional Azure charges](https://learn.microsoft.com/azure/foundry/agents/how-to/tools/file-search).
   Retrieval and citations are not guaranteed for every answer; verify benchmark
   comparisons against the source, particularly when a citation is missing.

   The script also creates or updates the `intune-assistant-api-<projectName>` OpenAPI connection
   using the **project's managed identity**. Run `az account set` for the subscription
   containing the Foundry account first. The deploying identity needs permission to
   write project connections (for example, Foundry Project Manager) in addition to
   creating agents. The Function App Easy Auth allow-list already includes the project
   identity; do not grant it Microsoft Graph permissions. Use the client ID GUID as the
   connection audience, not the `functionAppAudience` Application ID URI.
   Use `foundryProjectEndpoint` directly; `foundryAccountEndpoint` is the Cognitive
   Services endpoint, not the Foundry project endpoint.
   Connection names include the project name because Azure enforces account-wide
   uniqueness and an existing connection can only be updated by its owning project.

## Post-deployment validation

1. `curl https://<functionAppDefaultHostName>/api/meta/health` — expect `401` (Easy Auth
   blocking, confirming it's active) or, if you've temporarily allowed your own identity
   for testing, a `200` with `"status":"healthy"`.
2. In the Foundry playground, open the `intune-assistant` agent and ask: *"Is the tool
   endpoint reachable?"* — expect a `getHealth` tool call and a healthy response.
3. Ask: *"What does our Intune environment look like?"* — expect a `getTenantOverview`
   call with real counts.
4. Ask a specific question about the CIS benchmark — expect a file-search call and a
   citation identifying the uploaded benchmark.
5. Check Application Insights (`appi-intuneassistant-<env>-<token>`) for the resulting
   traces and confirm `client-request-id` correlation IDs appear in the logs.
6. Optionally compare response consistency by sending the same prompt repeatedly:
   ```powershell
   ./scripts/test-agent-consistency.ps1 `
     -ProjectEndpoint "<foundryProjectEndpoint>" `
     -Prompt "Describe Microsoft Intune in 5 words" `
     -Iterations 20 `
     -Temperature 0
   ```
   Foundry does not accept `temperature` on Responses requests for agents, so `-Temperature`
   copies the source version (`-AgentVersion`, default latest) into a version of the
   separate `<AgentName>-temperature-test` agent (`-TestAgentName`) with that temperature.
   The production agent is not changed. Omit `-Temperature` to test the source version as-is.
   Each response prints as it arrives, followed by a count of distinct responses. Test
   agent versions are retained; delete the test agent when no longer needed.

## Troubleshooting

If deployment fails with `FlagMustBeSetForRestore`, a soft-deleted Foundry account
still reserves the name. To permanently discard it rather than restore it, sign in
with `az login`, then run:

```powershell
./scripts/purge-foundry-account.ps1 `
  -SubscriptionId "<SUBSCRIPTION_ID>" `
  -ResourceGroupName "rg-intuneassistant-test" `
  -AccountName "aif-intuneassistant-test-3i2jzr" `
  -Location "westeurope" `
  -WhatIf
```

Use the failed account's subscription, original resource group, name, and location.
Remove `-WhatIf` to purge; the script asks for confirmation. **Purging is irreversible
and prevents restoration of the account and its data.** Your identity needs permission
to purge Cognitive Services accounts. After the purge succeeds, retry the Bicep
deployment. The script does not delete active accounts or the resource group.

| Symptom | Likely cause | Fix |
|---|---|---|
| Tool returns `count: 0` with `items: [null]`, and Application Insights logs `CuratedPropertySets.ContainsKey` on a null value | Older response formatter depends on profile script-scoped state that is unavailable during function invocation | Publish the updated Function App code; the formatter now initializes its property sets within each call. No agent or Bicep redeployment is needed |
| 401 from Graph inside a function | Managed identity not yet granted app roles, or Entra propagation delay | Re-check `graphAppRoleAssignments` module deployed; wait a few minutes and retry |
| 403 from Graph inside a function | Missing/incorrect Graph application permission for that endpoint | Check docs/PERMISSIONS.md mapping, confirm admin consent was granted (app-only permissions are auto-consented by the Graph Bicep extension's role assignment, but verify in the Entra portal under the Function App's service principal → API permissions) |
| Foundry reports `tool_user_error` or a 401 calling the Function App | Incorrect connection audience or Easy Auth allow-list | Set the OpenAPI project connection audience to `functionAppClientId` (the app registration client ID GUID), and confirm the project identity object ID is in `allowedPrincipalIds`. Redeploy the agent to update its connection |
| Agent API returns `404 Project not found` after deleting/purging and recreating the account/project, although ARM reports `Succeeded` | The recreated project may not be registered correctly in the agent data plane | Verify `foundryProjectEndpoint` and access permissions first. If a fresh-name project works but the reused name does not, set `foundryProjectName` to a new name, redeploy the infrastructure, and use the new `foundryProjectEndpoint`. An incremental deployment leaves the old project untouched |
| Deployment fails on Graph modules with a permissions error | Deploying principal lacks `AppRoleAssignment.ReadWrite.All`/`Application.Read.All` | Grant and admin-consent those Graph application permissions to the deploying service principal |
| Deployment fails with "service principal not found" on the app-role-assignment module | Entra propagation delay after Function App identity creation | Re-run the same `az deployment sub create` command — idempotent |
| Graph calls intermittently fail/slow down | Throttling (429) | `Invoke-GraphRequest` already retries with backoff honouring `Retry-After`; check Application Insights for repeated 429s and consider narrowing `top`/`maxPoliciesScanned` on the calling function |

## Local development

```powershell
cd src
Copy-Item local.settings.json.sample local.settings.json   # fill in placeholders, never commit this file
az login                                                   # Get-GraphToken falls back to `az account get-access-token`
func start
```

`local.settings.json` has no secrets checked in — `AzureWebJobsStorage` uses the storage
emulator (`UseDevelopmentStorage=true`) locally, and Graph auth falls back to your `az
login` session (see `src/modules/GraphCore/Get-GraphToken.ps1`). Your signed-in account
needs delegated or admin-consented access to the same Graph scopes listed in
docs/PERMISSIONS.md to get realistic responses locally.

## Rollback / teardown

- **Roll back a bad function deployment**: re-run `func azure functionapp publish` with a
  previous commit checked out, or use the Function App's deployment slots if you add one
  (not provisioned by default in this phase).
- **Roll back infrastructure**: re-run `az deployment sub create` with a prior
  `main.bicepparam`/`main.bicep` from git history — Bicep deployments are declarative and
  idempotent, so re-applying an old template converges the environment back.
- **Full teardown**:
  ```powershell
  az group delete --name rg-intuneassistant-<env> --yes --no-wait
  az ad app delete --id <appRegistration appId output>
  ```
  The resource group delete removes all Azure resources (Function App, storage, Foundry
  account/project, Log Analytics, App Insights). The Entra application registration and
  its service principal are **not** inside the resource group and must be deleted
  separately, as shown.
