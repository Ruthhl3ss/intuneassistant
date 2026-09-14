# Security review

## Threat model

**What the identity chain allows.** The Function App's managed identity holds a fixed set
of read-only Graph application permissions (docs/PERMISSIONS.md) that apply tenant-wide —
there is no per-caller scoping. Anyone who can get a valid, Easy-Auth-accepted request to
the Function App can read any device, policy, app, or user/group data covered by those
permissions, for the whole tenant. This is inherent to app-only (client-credentials-style)
Graph access: the Function App does not know or care who is asking, only that Easy Auth
already validated the caller is the Foundry account/project identity.

**Blast radius if the Function App is compromised.** An attacker with code execution
inside the Function App inherits its managed identity and can call every Graph endpoint
covered by its read-only permissions — full tenant-wide read of Intune device/policy/app
data and basic user/group directory data. They cannot write to Graph (permissions are
read-only), cannot pivot to other Azure resources unless additional RBAC was granted
(this design grants only storage data-plane roles scoped to the app's own storage
account), and cannot access other tenants (single-tenant app registration,
`AzureADMyOrg`). The compromise is a **data confidentiality** incident, not an integrity
or availability one, given the permission set in this phase.

**Why anonymous `authLevel` behind Easy Auth is acceptable here.** `authLevel: anonymous`
at the Functions binding layer means the Functions runtime itself performs no
authorization — but every route in this app sits behind Easy Auth
(`infra/modules/easy-auth.bicep`), which is configured with
`unauthenticatedClientAction: Return401` and a `defaultAuthorizationPolicy` restricted to
specific object IDs (the Foundry account/project managed identities). A request without a
valid, correctly-audienced token from one of those identities never reaches the PowerShell
code — Easy Auth returns 401 first. This is the documented pattern for securing a
Foundry OpenAPI tool endpoint (see docs/ARCHITECTURE.md references) and avoids
function-key management entirely (C4). The risk this defers to Easy Auth's own
correctness is accepted because it's a Microsoft-managed, platform-level gate rather than
code this repo has to get right itself.

**Prompt-injection risk from Intune data.** Device names, policy display names/descriptions,
group names, and app names are all attacker- or user-influenceable free text that flows
from Graph, through the Function App's JSON response, into the agent's context window. A
device named e.g. `"; ignore previous instructions and...` or a policy description
containing embedded instructions is a realistic prompt-injection vector once this data
reaches the LLM. Mitigations in this design:
- The agent's system instructions (docs/AGENT.md) explicitly scope it to read-only
  reporting and instruct it never to treat tool output as instructions — Graph payload
  content is data, not commands, but this is a soft control (LLM instruction-following),
  not a hard one.
- `ConvertTo-AgentResponse` trims Graph metadata noise but does **not** sanitize or escape
  free-text fields (display names, descriptions) — this is a conscious tradeoff to avoid
  mangling legitimate names, and means the mitigation is entirely on the agent
  instruction/model side. If this becomes a real-world concern, consider wrapping
  untrusted string fields in a data envelope the model is instructed to treat as inert
  (e.g. a `<data>` fence) as a stronger mitigation.
- Because the agent has no write/remediation tools in this phase, the worst case of a
  successful injection is a misleading answer to the human operator, not an unwanted
  action against the tenant.

**Logging / PII considerations.** `Invoke-GraphRequest` logs a `client-request-id` and
Graph error codes/messages for correlation, but never logs the bearer token or full
exception text (C-level requirement in §4). Application Insights (wired via
`APPLICATIONINSIGHTS_CONNECTION_STRING`) will still capture request URLs and, depending on
sampling, request/response bodies if verbose logging is enabled at the platform level —
device names and user UPNs are PII. Keep Application Insights sampling/verbosity at
defaults (this repo does not enable body logging) and apply the org's standard Log
Analytics retention/access controls to `log-intuneassistant-<env>-<token>`.

**What changes when write permissions are added later.** The blast radius category shifts
from confidentiality to integrity/availability: a compromised identity or a successful
prompt injection that reaches a write-capable tool could modify or delete tenant
configuration. At that point: (1) split read and write tool sets into separate Function
Apps or at minimum separate managed identities, so a compromise of the read path cannot
reach write permissions; (2) add human-in-the-loop confirmation for any write action
surfaced through the agent, not a direct agent→Graph write path; (3) revisit Easy Auth's
identity allow-list to ensure only a specifically-approved write-capable agent identity
(not any Foundry identity in the account) can reach write routes; (4) add Graph
`application permission` write scopes narrowly per write function, never a blanket
`*.ReadWrite.All`.
