@description('Name of the Microsoft Foundry (Cognitive Services AIServices) account.')
param name string

@description('Azure region. Must support the Foundry Agent Service and the chosen model.')
param location string

@description('Tags applied to the resource.')
param tags object

resource account 'Microsoft.CognitiveServices/accounts@2025-04-01-preview' = {
  name: name
  location: location
  tags: tags
  kind: 'AIServices'
  sku: {
    name: 'S0'
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    customSubDomainName: name
    publicNetworkAccess: 'Enabled'
    disableLocalAuth: true // no API-key auth; agents and callers use Entra ID
    allowProjectManagement: true
  }
}

output id string = account.id
output name string = account.name
output principalId string = account.identity.principalId
output endpoint string = account.properties.endpoint
