extension microsoftGraphV1

@description('Principal (object) ID of the Function App system-assigned managed identity to grant Graph application permissions to.')
param functionAppPrincipalId string

@description('''
Application permission names (Graph app roles) to grant, read-only only.
Trim this list to the minimum your functions actually need — see docs/PERMISSIONS.md
for a function-by-function mapping. Do not add *.ReadWrite.* entries here; this module
does not validate that, so the human deploying it is the enforcement point (see C3).
''')
param graphApplicationPermissions array = [
  'DeviceManagementManagedDevices.Read.All'
  'DeviceManagementConfiguration.Read.All'
  'DeviceManagementApps.Read.All'
  'DeviceManagementServiceConfig.Read.All'
  'DeviceManagementRBAC.Read.All'
  'Device.Read.All'
  'Group.Read.All'
  'User.Read.All'
]

// Well-known Microsoft Graph app role IDs (GUIDs are stable across tenants because they
// are defined on Microsoft's first-party Graph service principal). VERIFY against your
// own tenant before relying on this in production:
//   GET https://graph.microsoft.com/v1.0/servicePrincipals(appId='00000003-0000-0000-c000-000000000000')?$select=appRoles
// and cross-check each name -> id pair in docs/PERMISSIONS.md.
var graphAppRoleIds = {
  'DeviceManagementManagedDevices.Read.All': '2f51be20-0bb4-4fed-bf7b-db946066c75e'
  'DeviceManagementConfiguration.Read.All': 'dc377aa6-52d8-4e23-b271-2a7ae04cedf3'
  'DeviceManagementApps.Read.All': '7a6ee1e7-141e-4cec-ae74-d9db155731ff'
  'DeviceManagementServiceConfig.Read.All': '06a5fe6d-c49d-46a7-b082-56b1b14103c7'
  'DeviceManagementRBAC.Read.All': '58ca0d9a-1575-47e1-a3cb-007ef2e4583b'
  'Device.Read.All': '7438b122-aefc-4978-80ed-43db9fcc7715'
  'Group.Read.All': '5b567255-7703-4780-807c-7be8301ae99b'
  'User.Read.All': 'df021288-bdef-4463-88db-98f22de89214'
  'Directory.Read.All': '7ab1d382-f21e-4acd-a863-ba3e13f7da61'
}

var msGraphAppId = '00000003-0000-0000-c000-000000000000'

resource msGraphSp 'Microsoft.Graph/servicePrincipals@v1.0' existing = {
  appId: msGraphAppId
}

resource assignments 'Microsoft.Graph/appRoleAssignedTo@v1.0' = [
  for permission in graphApplicationPermissions: {
    appRoleId: graphAppRoleIds[permission]
    principalId: functionAppPrincipalId
    resourceId: msGraphSp.id
  }
]
