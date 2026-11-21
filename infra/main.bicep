targetScope = 'subscription'

@description('Environment name (e.g. dev, test, prod). Used in resource names and as a tag.')
@allowed(['dev', 'test', 'prod'])
param environmentName string = 'dev'

@description('Azure region for all resources.')
param location string = 'westeurope'

@description('Owner tag value (e.g. team or individual email) applied to all resources.')
param owner string

@description('Cost center tag value applied to all resources.')
param costCenter string = 'unassigned'

@description('Graph application permissions (read-only) to grant the Function App managed identity. Trim to the minimum your deployed functions need.')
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

@description('Foundry model deployment name / underlying model / version / capacity.')
param foundryModelDeploymentName string = 'gpt-4.1-mini'
param foundryModelName string = 'gpt-4.1-mini'
param foundryModelVersion string = '2025-04-14'
param foundryModelCapacity int = 20

@description('Foundry project resource name. Use a fresh name if a purged/recreated project remains unavailable through the agent API.')
@minLength(1)
param foundryProjectName string = 'intuneassistant-agent'

@description('Log Analytics retention in days.')
param logRetentionInDays int = 30

@description('Suffix appended to globally-unique resource names (lowercase letters and digits only). Changing it creates a new set of resources.')
@minLength(3)
@maxLength(6)
param resourceSuffix string

var allowedSuffixCharacters = 'abcdefghijklmnopqrstuvwxyz0123456789'
var invalidSuffixCharacters = filter(
  range(0, length(resourceSuffix)),
  i => !contains(allowedSuffixCharacters, substring(resourceSuffix, i, 1))
)
var resourceToken = empty(invalidSuffixCharacters)
  ? resourceSuffix
  : fail('resourceSuffix must contain only lowercase letters and digits')
var namePrefix = 'intuneassistant'

var tags = {
  owner: owner
  environment: environmentName
  costcenter: costCenter
  deployedBy: 'bicep'
  repo: 'intuneassistant'
}

var names = {
  resourceGroup: 'rg-${namePrefix}-${environmentName}'
  logAnalytics: 'log-${namePrefix}-${environmentName}-${resourceToken}'
  appInsights: 'appi-${namePrefix}-${environmentName}-${resourceToken}'
  storage: take(toLower('st${namePrefix}${environmentName}${resourceToken}'), 24)
  appServicePlan: 'asp-${namePrefix}-${environmentName}-${resourceToken}'
  functionApp: 'func-${namePrefix}-${environmentName}-${resourceToken}'
  appRegistration: 'IntuneAssistant Function App (${environmentName})'
  appRegistrationUri: '${namePrefix}-${environmentName}-${resourceToken}'
  foundryAccount: 'aif-${namePrefix}-${environmentName}-${resourceToken}'
  foundryProject: foundryProjectName
}

module rg 'modules/resource-group.bicep' = {
  name: 'rg-deploy'
  params: {
    name: names.resourceGroup
    location: location
    tags: tags
  }
}

module logAnalytics 'modules/log-analytics.bicep' = {
  name: 'log-deploy'
  scope: resourceGroup(names.resourceGroup)
  params: {
    name: names.logAnalytics
    location: location
    tags: tags
    retentionInDays: logRetentionInDays
  }
  dependsOn: [rg]
}

module appInsights 'modules/app-insights.bicep' = {
  name: 'appi-deploy'
  scope: resourceGroup(names.resourceGroup)
  params: {
    name: names.appInsights
    location: location
    tags: tags
    logAnalyticsWorkspaceId: logAnalytics.outputs.id
  }
}

module storage 'modules/storage-account.bicep' = {
  name: 'storage-deploy'
  scope: resourceGroup(names.resourceGroup)
  params: {
    name: names.storage
    location: location
    tags: tags
  }
  dependsOn: [rg]
}

module appServicePlan 'modules/app-service-plan.bicep' = {
  name: 'asp-deploy'
  scope: resourceGroup(names.resourceGroup)
  params: {
    name: names.appServicePlan
    location: location
    tags: tags
  }
  dependsOn: [rg]
}

module functionApp 'modules/function-app.bicep' = {
  name: 'func-deploy'
  scope: resourceGroup(names.resourceGroup)
  params: {
    name: names.functionApp
    location: location
    tags: tags
    appServicePlanId: appServicePlan.outputs.id
    storageAccountName: storage.outputs.name
    storageAccountBlobEndpoint: storage.outputs.primaryBlobEndpoint
    deploymentContainerName: storage.outputs.deploymentContainerName
    appInsightsConnectionString: appInsights.outputs.connectionString
  }
  dependsOn: [rg]
}

module storageRbac 'modules/rbac.bicep' = {
  name: 'storage-rbac-deploy'
  scope: resourceGroup(names.resourceGroup)
  params: {
    storageAccountName: storage.outputs.name
    functionAppPrincipalId: functionApp.outputs.principalId
  }
}

// Entra application registration used as the Easy Auth registration / OpenAPI tool audience.
// Deployed at the subscription's home tenant via the Microsoft Graph Bicep extension.
module appRegistration 'modules/app-registration.bicep' = {
  name: 'appreg-deploy'
  scope: resourceGroup(names.resourceGroup)
  params: {
    displayName: names.appRegistration
    uriName: names.appRegistrationUri
  }
  dependsOn: [rg]
}

// Grants the Function App's own managed identity its Graph read-only application permissions.
// Requires the deploying principal to hold Graph AppRoleAssignment.ReadWrite.All + Application.Read.All
// (see docs/ARCHITECTURE.md). Depends implicitly on functionApp.outputs.principalId existing in Entra,
// which can lag briefly after creation — re-run the deployment if this module fails with "principal not found".
module graphAppRoleAssignments 'modules/graph-app-role-assignments.bicep' = {
  name: 'graph-roles-deploy'
  scope: resourceGroup(names.resourceGroup)
  params: {
    functionAppPrincipalId: functionApp.outputs.principalId
    graphApplicationPermissions: graphApplicationPermissions
  }
  dependsOn: [rg]
}

module foundryAccount 'modules/foundry-account.bicep' = {
  name: 'foundry-account-deploy'
  scope: resourceGroup(names.resourceGroup)
  params: {
    name: names.foundryAccount
    location: location
    tags: tags
  }
  dependsOn: [rg]
}

module foundryProject 'modules/foundry-project.bicep' = {
  name: 'foundry-project-deploy'
  scope: resourceGroup(names.resourceGroup)
  params: {
    accountName: foundryAccount.outputs.name
    projectName: names.foundryProject
    location: location
    tags: tags
  }
}

module foundryModelDeployment 'modules/foundry-model-deployment.bicep' = {
  name: 'foundry-model-deploy'
  scope: resourceGroup(names.resourceGroup)
  params: {
    accountName: foundryAccount.outputs.name
    deploymentName: foundryModelDeploymentName
    modelName: foundryModelName
    modelVersion: foundryModelVersion
    capacity: foundryModelCapacity
  }
  // Foundry child-resource writes can lock the parent account; do not run them in parallel.
  dependsOn: [foundryProject]
}

// Restrict the Function App to callers presenting a token for this app's audience AND
// coming from the Foundry account/project's own managed identity (object ID allow-list).
module easyAuth 'modules/easy-auth.bicep' = {
  name: 'easy-auth-deploy'
  scope: resourceGroup(names.resourceGroup)
  params: {
    functionAppName: functionApp.outputs.name
    tenantId: functionApp.outputs.tenantId
    appRegistrationClientId: appRegistration.outputs.appId
    allowedAudience: appRegistration.outputs.identifierUri
    allowedPrincipalIds: [
      foundryAccount.outputs.principalId
      foundryProject.outputs.principalId
    ]
  }
}

output resourceGroupName string = names.resourceGroup
output functionAppName string = functionApp.outputs.name
output functionAppDefaultHostName string = functionApp.outputs.defaultHostName
output functionAppAudience string = appRegistration.outputs.identifierUri
output functionAppClientId string = appRegistration.outputs.appId
output foundryAccountName string = foundryAccount.outputs.name
output foundryAccountEndpoint string = foundryAccount.outputs.endpoint
output foundryProjectName string = foundryProject.outputs.name
output foundryProjectEndpoint string = foundryProject.outputs.endpoint
output foundryModelDeploymentName string = foundryModelDeployment.outputs.name
