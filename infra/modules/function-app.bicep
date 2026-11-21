@description('Name of the Function App. Also used as the default host name (<name>.azurewebsites.net).')
param name string

@description('Azure region.')
param location string

@description('Tags applied to the resource.')
param tags object

@description('Resource ID of the Flex Consumption App Service plan.')
param appServicePlanId string

@description('Name of the storage account backing the Flex Consumption deployment package and runtime storage.')
param storageAccountName string

@description('Primary blob endpoint of the storage account.')
param storageAccountBlobEndpoint string

@description('Name of the blob container used for the deployment package.')
param deploymentContainerName string

@description('Application Insights connection string.')
@secure()
param appInsightsConnectionString string

@description('Maximum scale-out instance count for the Flex Consumption plan.')
@minValue(40)
@maxValue(1000)
param maximumInstanceCount int = 100

@description('Per-instance memory size in MB for the Flex Consumption plan.')
@allowed([512, 2048, 4096])
param instanceMemoryMB int = 2048

resource functionApp 'Microsoft.Web/sites@2024-04-01' = {
  name: name
  location: location
  tags: tags
  kind: 'functionapp,linux'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    serverFarmId: appServicePlanId
    httpsOnly: true
    publicNetworkAccess: 'Enabled'
    siteConfig: {
      minTlsVersion: '1.2'
      ftpsState: 'Disabled'
      appSettings: [
        {
          name: 'AzureWebJobsStorage__accountName'
          value: storageAccountName
        }
        {
          name: 'APPLICATIONINSIGHTS_CONNECTION_STRING'
          value: appInsightsConnectionString
        }
        {
          name: 'FUNCTIONS_EXTENSION_VERSION'
          value: '~4'
        }
        {
          name: 'GRAPH_API_BASE_V1'
          value: 'https://graph.microsoft.com/v1.0'
        }
        {
          name: 'GRAPH_API_BASE_BETA'
          value: 'https://graph.microsoft.com/beta'
        }
      ]
    }
    functionAppConfig: {
      deployment: {
        storage: {
          type: 'blobContainer'
          value: '${storageAccountBlobEndpoint}${deploymentContainerName}'
          authentication: {
            type: 'SystemAssignedIdentity'
          }
        }
      }
      scaleAndConcurrency: {
        maximumInstanceCount: maximumInstanceCount
        instanceMemoryMB: instanceMemoryMB
      }
      runtime: {
        name: 'powershell'
        version: '7.6'
      }
    }
  }
}

output id string = functionApp.id
output name string = functionApp.name
output defaultHostName string = functionApp.properties.defaultHostName
output principalId string = functionApp.identity.principalId
output tenantId string = functionApp.identity.tenantId
