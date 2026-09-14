# Permissions

All permissions below are **application** (not delegated) and **read-only**. Assigned to
the Function App's system-assigned managed identity via
`infra/modules/graph-app-role-assignments.bicep`.

## Permission → appRoleId → why

| Permission | appRoleId (GUID) | Why |
|---|---|---|
| `DeviceManagementManagedDevices.Read.All` | `2f51be20-0bb4-4fed-bf7b-db946066c75e` | Device inventory, hardware detail, configuration/compliance states |
| `DeviceManagementConfiguration.Read.All` | `dc377aa6-52d8-4e23-b271-2a7ae04cedf3` | Settings Catalog policies, legacy device configurations, conflict/deviceState endpoints |
| `DeviceManagementApps.Read.All` | `7a6ee1e7-141e-4cec-ae74-d9db155731ff` | Mobile app inventory and assignments |
| `DeviceManagementServiceConfig.Read.All` | `06a5fe6d-c49d-46a7-b082-56b1b14103c7` | Reserved for endpoint security/intents and device health scripts (planned functions, see "Known gaps") |
| `DeviceManagementRBAC.Read.All` | `58ca0d9a-1575-47e1-a3cb-007ef2e4583b` | Reserved for scope tag / RBAC-aware listing (not yet used by an implemented function; trim if unneeded) |
| `Device.Read.All` | `7438b122-aefc-4978-80ed-43db9fcc7715` | Entra device object lookups (Autopilot/device identity cross-reference, planned) |
| `Group.Read.All` | `5b567255-7703-4780-807c-7be8301ae99b` | resolveGroup, assignment target name resolution |
| `User.Read.All` | `df021288-bdef-4463-88db-98f22de89214` | resolveUser |

`Directory.Read.All` (`7ab1d382-f21e-4acd-a863-ba3e13f7da61`) is **not** requested — every
directory lookup this app needs (`users`, `groups`) is covered by the narrower
`User.Read.All`/`Group.Read.All` roles.

**These GUIDs are the well-known values for Microsoft's first-party Graph service
principal and are stable across tenants, but verify them against your own tenant before
a production deployment:**
```
GET https://graph.microsoft.com/v1.0/servicePrincipals(appId='00000003-0000-0000-c000-000000000000')?$select=appRoles
```
Cross-check each `value` (permission name) against its `id` (appRoleId) in the response.

## Function → Graph endpoint → permission

| Function | Route | Graph endpoint(s) | API version | Permission(s) |
|---|---|---|---|---|
| GetHealth | `GET /meta/health` | none | — | none |
| GetTenantOverview | `GET /meta/tenant-overview` | `/deviceManagement/managedDeviceOverview`, `/deviceManagement/managedDevices`, `/deviceManagement/configurationPolicies`, `/deviceManagement/deviceConfigurations`, `/deviceManagement/deviceCompliancePolicies`, `/deviceManagement/configurationPolicies/{id}/deviceStateSummary` | v1.0 + beta | `DeviceManagementManagedDevices.Read.All`, `DeviceManagementConfiguration.Read.All` |
| GetManagedDevices | `GET /devices/managed-devices` | `/deviceManagement/managedDevices` | v1.0 | `DeviceManagementManagedDevices.Read.All` |
| GetManagedDeviceById | `GET /devices/managed-devices/{id}` | `/deviceManagement/managedDevices/{id}` | v1.0 | `DeviceManagementManagedDevices.Read.All` |
| GetDeviceConfigurationStates | `GET /devices/managed-devices/{id}/configuration-states` | `/deviceManagement/managedDevices/{id}/deviceConfigurationStates` | v1.0 | `DeviceManagementManagedDevices.Read.All`, `DeviceManagementConfiguration.Read.All` |
| GetDeviceCompliancePolicyStates | `GET /devices/managed-devices/{id}/compliance-states` | `/deviceManagement/managedDevices/{id}/deviceCompliancePolicyStates` | v1.0 | `DeviceManagementManagedDevices.Read.All`, `DeviceManagementConfiguration.Read.All` |
| GetConfigurationPolicies | `GET /policies/configuration-policies` | `/deviceManagement/configurationPolicies[/{id}]` | beta | `DeviceManagementConfiguration.Read.All` |
| GetDeviceConfigurations | `GET /policies/device-configurations` | `/deviceManagement/deviceConfigurations[/{id}]` | v1.0 | `DeviceManagementConfiguration.Read.All` |
| GetPolicyAssignments | `GET /policies/{policyType}/{id}/assignments` | `/deviceManagement/{policyType}/{id}/assignments`, `/groups/{id}` | beta (configurationPolicies) / v1.0 (others, and group lookup) | `DeviceManagementConfiguration.Read.All` or `DeviceManagementApps.Read.All`, `Group.Read.All` |
| GetMobileApps | `GET /apps/mobile-apps` | `/deviceAppManagement/mobileApps` | v1.0 | `DeviceManagementApps.Read.All` |
| GetPolicyConflicts | `GET /conflicts/policy-conflicts` | `/deviceManagement/configurationPolicies`, `.../deviceStateSummary`, `.../deviceStates` | beta | `DeviceManagementConfiguration.Read.All` |
| GetDeviceConflicts | `GET /conflicts/device-conflicts/{id}` | `/deviceManagement/managedDevices/{id}/deviceConfigurationStates`, `.../deviceCompliancePolicyStates` | v1.0 | `DeviceManagementManagedDevices.Read.All`, `DeviceManagementConfiguration.Read.All` |
| ResolveUser | `GET /directory/users/resolve` | `/users` | v1.0 | `User.Read.All` |
| ResolveGroup | `GET /directory/groups/resolve` | `/groups[/{id}]`, `/groups/{id}/transitiveMembers/$count` | v1.0 | `Group.Read.All` |

## Deploying identity permissions (separate from the Function App's runtime permissions)

The principal running `az deployment sub create` (the GitHub Actions OIDC service
principal) needs, in addition to a subscription-level Contributor (or narrower
custom) Azure RBAC role:

- Microsoft Graph **application permission** `AppRoleAssignment.ReadWrite.All` (admin-consented)
- Microsoft Graph **application permission** `Application.Read.All` (admin-consented)

These are required by the Microsoft Graph Bicep extension calls in
`graph-app-role-assignments.bicep` and `app-registration.bicep` — plain Azure RBAC does
not cover Graph-extension resource writes. See docs/ARCHITECTURE.md for the deployment
stacks caveat.

## Known gaps (functions listed in the original brief, not yet implemented)

`Get-SettingOverlap`, `Get-AssignmentOverlap`, `Get-ComplianceFailureSummary`, endpoint
security/intents listing, device health scripts/remediation scripts listing, app
protection/app configuration policies, detected/discovered apps per device, Windows
Autopilot device identity lookup, stale device report, device ↔ Entra device
cross-reference. These are real, scoped functions that fit the same `GraphCore` pattern
and are the natural next slice of work — not placeholders inside this repo, simply not
yet built.
