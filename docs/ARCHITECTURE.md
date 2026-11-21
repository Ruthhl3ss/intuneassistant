# Architecture & decisions

Read-only Intune assistant: a PowerShell Azure Function App that calls Microsoft Graph
via raw REST, exposed to a Microsoft Foundry agent as an OpenAPI 3.1 tool, driven from
the Foundry playground.

## Identity chain

```
You (Foundry playground user)
  └── Entra sign-in to Foundry project (RBAC: Azure AI User / Developer on the project)
        │
        ▼
Foundry agent (Microsoft Foundry Agent Service)
  └── OpenAPI tool, auth type = managed identity
      System-assigned identity on the Foundry project, audience = client ID
      of the Function App's Entra application (Easy Auth registration)
        │  Bearer token, aud = Function App application client ID
        ▼
Function App (system-assigned managed identity, Easy Auth / App Service auth enabled)
  └── Easy Auth validates the incoming token: issuer = tenant, audience = Function App's
      app registration client ID, and restricts to the Foundry identity's Object ID
      (specific identities allow-list)
        │
        ▼
PowerShell function code
  └── Get-GraphToken calls IDENTITY_ENDPOINT / IDENTITY_HEADER
      → Entra issues a token for the Function App's own system-assigned MI,
        audience = https://graph.microsoft.com
        │
        ▼
Microsoft Graph
  └── Authorizes via application role assignments (app roles) granted to the
      Function App's managed identity service principal — read-only Intune/Directory scopes
```

Each hop holds exactly one identity's privilege — nothing is passed through. The
Function App's MI never sees the caller's identity; it always acts as itself with its
own fixed, least-privilege Graph app roles. The Foundry→Function hop is authorized
separately via Easy Auth's allow-list, not via Graph permissions.

## Decisions (locked, do not re-litigate without reason)

| Area | Decision | Why |
|---|---|---|
| Interaction surface | OpenAPI 3.1 tool consumed by Foundry agent, used via Foundry playground | Fewest moving parts; MCP extension does not support PowerShell Function Apps |
| Tenancy | Single tenant | No MSP/cross-tenant requirement in scope |
| Graph API version | v1.0 where sufficient, beta where required (Settings Catalog, several reports) — labelled per function | Some Intune surfaces are beta-only |
| Subscription/region | Placeholder in `main.bicepparam`, filled in before deploy | User will supply real subscription ID |
| Naming | `<abbrev>-intuneassistant-<env>-<token>` (Microsoft CAF abbreviations), `token` = `resourceSuffix` from `main.bicepparam` (3-6 lowercase letters/digits) for globally-unique resources | Explicit, stable names you control; idempotent across redeployments |
| Existing resources | None — everything created fresh | Greenfield build |
| Networking | Public endpoint + Easy Auth | Matches documented Foundry OpenAPI managed-identity pattern; VNet adds complexity not justified at this scale |
| Hosting plan | Flex Consumption | Modern serverless PowerShell plan, fast cold start, no idle cost |
| Scale | < 1,000 devices | Per-device fan-out is viable for device-scoped functions; reporting endpoints still preferred for tenant-wide aggregates to reduce round-trips |
| Pipeline | GitHub Actions + OIDC (workload identity federation), system-assigned MI | Repo is on GitHub; no stored secrets; only this Function App uses the identity so system-assigned is simpler than user-assigned |
| Agent model | GPT-4o-mini class | Cost/latency appropriate for tool-calling + summarizing structured JSON |
| Docs language | English | — |
| Out of scope (phase 1) | Any write/remediation action, Conditional Access data, Microsoft Defender data | Read-only phase; Autopilot **lookup** (read-only) stays in scope per §5 |

## Hosting plan: Flex Consumption vs EP1

Flex Consumption is chosen: pay-per-execution with fast cold start (~1s class), supports
VNet integration if this design moves to private networking later, and system-assigned
managed identity works the same as on EP1. EP1 (Elastic Premium) would be justified if the
agent were used continuously by many concurrent users and cold start were unacceptable —
not the case at the stated scale (single small tenant, interactive playground usage).

## System-assigned vs user-assigned managed identity

System-assigned is chosen because exactly one resource (the Function App) needs the Graph
app-role assignments and its lifecycle is 1:1 with the Function App (deleting the app
should also remove the identity and its role assignments — CAF guidance). A user-assigned
identity would be preferable only if the same identity needed to be shared across multiple
Function Apps/slots, which is not the case here.

## Graph app-role assignment via Bicep — caveats

`Microsoft.Graph/appRoleAssignedTo@v1.0` (via the `microsoftGraphV1` Bicep extension)
requires the **deploying principal** to hold Graph API permissions
`AppRoleAssignment.ReadWrite.All` and `Application.Read.All` — plain Azure RBAC
(Owner/Contributor) on the subscription is **not** sufficient, because this is a Graph
API call proxied through the Bicep extension, not an ARM operation. The GitHub Actions
OIDC service principal used for deployment must be granted these two Graph application
permissions (with admin consent) in addition to its subscription Contributor role.

There are reported incompatibilities between the Microsoft Graph Bicep extension and
**deployment stacks** (`az stack sub create`) — this repo deploys with plain
`az deployment sub create`, not deployment stacks, to avoid that issue. If deployment
stacks become a requirement later, the Graph app-role assignment module may need to be
deployed as a separate, non-stack step.

There is also an Entra **propagation delay** (typically seconds, occasionally longer)
between creating the Function App's managed identity and that identity's service
principal being queryable by the Graph extension for role assignment. `main.bicep`
depends the app-role-assignment module on the Function App module explicitly; if a
deployment fails on "service principal not found", re-running the same deployment is
safe (idempotent) and normally succeeds once propagation completes.

## Foundry agent + tool: ARM-deployable?

The Foundry **account**, **project**, and **model deployment** are ARM/Bicep-deployable
(`Microsoft.CognitiveServices/accounts`, `.../accounts/projects`,
`.../accounts/deployments`) and are included as Bicep modules.

Foundry writes are ordered **account → project → model deployment** in `main.bicep`.
Project and model deployment operations can lock the same parent account; running them
in parallel can fail with `RequestConflict: Another operation is in progress`.
The model deployment explicitly depends on the project module to prevent that race.
Do not run separate deployments against the same account concurrently. After an
existing conflicting operation finishes, re-run the same deployment; no resource
deletion is needed.

The **agent definition** itself (system instructions, the OpenAPI tool attached to it,
its managed-identity auth configuration) is **not currently a stable ARM resource type** —
it is created via the Foundry Agents REST API / SDK against the project's endpoint. This
repo provides `scripts/deploy-agent.ps1`, a scripted (non-portal, non-click-ops) step that
calls that REST API using the same deploying identity's token, run as a follow-up step
in the GitHub Actions workflow after the Bicep deployment completes. This keeps the full
path CI-driven even though it isn't literally one `az deployment` call.

The script first creates or updates an OpenAPI project connection using ARM API
`2025-06-01`, with `authType: ProjectManagedIdentity`, the Function App target URL,
and its app registration client ID as the audience. The `functionAppAudience` output
remains the registered Application ID URI, but the Foundry connection must use
`functionAppClientId`: the URI caused tool calls to fail in the tested deployment.
The agent tool references that connection's full resource ID
with `auth.type: project_connection`. Direct account-managed-identity tool auth is
not supported for new subscriptions. The deploying identity must be allowed to write
project connections; the project identity itself is already allowed by Easy Auth and
does not receive Graph permissions.

`foundryProjectEndpoint` exposes the project's reported AI Foundry API endpoint; do
not construct it from the Cognitive Services `foundryAccountEndpoint`. The project
resource name is configurable with `foundryProjectName`. After deletion/purge and
recreation, a reused project name was visible in ARM but returned `Project not found`
from the agent API, while a fresh-name project worked. Changing this parameter is a
non-destructive recovery option: incremental deployment preserves the old project
and updates Easy Auth to allow the replacement project's managed identity.

## Threat model summary

See [docs/SECURITY.md](SECURITY.md) for the full write-up.
