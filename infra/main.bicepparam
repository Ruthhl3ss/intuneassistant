using 'main.bicep'

// Fill in before deploying — see docs/README.md "Deployment" section.
// The target subscription is selected via `az account set --subscription <SUBSCRIPTION_ID>`
// before running `az deployment sub create`; it is not a template parameter.

param environmentName = 'test'
param location = 'swedencentral'
param owner = 'nt@lab.nko-it.nl' //
param costCenter = 'unassigned'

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
param foundryModelCapacity = 20

param logRetentionInDays = 30
