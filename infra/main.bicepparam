using 'main.bicep'

// Fill in before deploying — see docs/README.md "Deployment" section.
// The target subscription is selected via `az account set --subscription <SUBSCRIPTION_ID>`
// before running `az deployment sub create`; it is not a template parameter.

param environmentName = 'dev'
param location = 'swedencentral'
param owner = 'dummy@example.com' //
param costCenter = 'unassigned'

// 3-6 lowercase letters/digits; appended to globally-unique resource names.
// Changing it deploys a new set of resources instead of updating the existing ones.
param resourceSuffix = 'nko03'

param graphApplicationPermissions = [
  'DeviceManagementManagedDevices.Read.All'
  'DeviceManagementConfiguration.Read.All'
  'DeviceManagementApps.Read.All'
  'DeviceManagementServiceConfig.Read.All'
  'DeviceManagementRBAC.Read.All'
  'Device.Read.All'
  'Group.Read.All'
  'User.Read.All'
]

param foundryModelDeploymentName = 'gpt-4.1-mini'
param foundryModelName = 'gpt-4.1-mini'
param foundryModelVersion = '2025-04-14'
param foundryModelCapacity = 200
param foundryProjectName = 'intuneassistant-agent-v2'

param logRetentionInDays = 30
