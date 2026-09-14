# Manual test matrix

Requires a deployed environment (or `func start` locally with `az login`) and a tenant
with at least a handful of managed devices and policies. Run after every deployment or
function change that isn't covered by `tests/GraphCore.Tests.ps1`.

| # | Function | Test | Expected result |
|---|---|---|---|
| 1 | GetHealth | `GET /api/meta/health` | 200, `status: healthy`, `tokenAcquisition: ok` |
| 2 | GetTenantOverview | `GET /api/meta/tenant-overview` | 200, non-null `platformSummary`, `complianceSummary`, `policyCounts` |
| 3 | GetManagedDevices | `GET /api/devices/managed-devices?os=Windows&top=5` | 200, all items have `operatingSystem: Windows`, `count <= 5` |
| 4 | GetManagedDevices | `GET /api/devices/managed-devices?top=500` | 400 (top exceeds max) |
| 5 | GetManagedDeviceById | `GET /api/devices/managed-devices/{valid-guid}` | 200, single item matching the ID |
| 6 | GetManagedDeviceById | `GET /api/devices/managed-devices/not-a-guid` | 400 |
| 7 | GetManagedDeviceById | `GET /api/devices/managed-devices/{random-guid}` | 404 |
| 8 | GetDeviceConfigurationStates | `GET /api/devices/managed-devices/{id}/configuration-states` | 200, items (possibly empty) with `state` values |
| 9 | GetDeviceCompliancePolicyStates | `GET /api/devices/managed-devices/{id}/compliance-states` | 200 |
| 10 | GetConfigurationPolicies | `GET /api/policies/configuration-policies?top=5` | 200, items without full settings (expandSettings defaults false) |
| 11 | GetConfigurationPolicies | `GET /api/policies/configuration-policies?policyId={id}&expandSettings=true` | 200, single item with a `settings` array |
| 12 | GetDeviceConfigurations | `GET /api/policies/device-configurations?displayName={known name}` | 200, matching item(s) |
| 13 | GetPolicyAssignments | `GET /api/policies/deviceConfigurations/{id}/assignments` | 200, items with `target`, `intent`, and resolved `groupDisplayName` where applicable |
| 14 | GetPolicyAssignments | `GET /api/policies/invalidType/{id}/assignments` | 400 |
| 15 | GetMobileApps | `GET /api/apps/mobile-apps?top=5` | 200 |
| 16 | GetPolicyConflicts | `GET /api/conflicts/policy-conflicts` | 200, items only for policies with `conflictDeviceCount > 0` or `errorDeviceCount > 0` |
| 17 | GetDeviceConflicts | `GET /api/conflicts/device-conflicts/{id-of-a-device-with-a-known-conflict}` | 200, items sorted error-before-conflict |
| 18 | ResolveUser | `GET /api/directory/users/resolve?upn={known upn}` | 200, single matching item |
| 19 | ResolveUser | `GET /api/directory/users/resolve` (no params) | 400 |
| 20 | ResolveGroup | `GET /api/directory/groups/resolve?displayName={known group prefix}` | 200, items with `transitiveMemberCount` populated |
| 21 | Easy Auth | Call any route without a bearer token | 401, no function code executed (confirm via absence of an Application Insights trace for that request) |
| 22 | Easy Auth | Call any route with a valid token for a *different* audience | 401 |
| 23 | Throttling | Temporarily lower a Graph app's throttling threshold (or run a burst of `GetManagedDevices` calls) | Requests succeed after retry; Application Insights shows `Write-Warning` retry log lines, not failures |
| 24 | Paging | Call `GetManagedDevices` with `top` below your tenant's device count and `MaxPages` effectively low | `truncated: true` and a warning in the response when more pages exist than fetched |

## Agent-level smoke test

Re-run the 10 example prompts in docs/AGENT.md § "Example prompts" against the deployed
agent in the Foundry playground after any change to `docs/agent-instructions.txt` or
`openapi/intune-tools.yaml`, and confirm the tool-call sequence matches what's documented.
