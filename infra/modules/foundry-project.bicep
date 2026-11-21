@description('Name of the Foundry account this project belongs to.')
param accountName string

@description('Name of the Foundry project.')
param projectName string

@description('Azure region (must match the parent account).')
param location string

@description('Tags applied to the resource.')
param tags object

resource account 'Microsoft.CognitiveServices/accounts@2025-04-01-preview' existing = {
  name: accountName
}

resource project 'Microsoft.CognitiveServices/accounts/projects@2025-04-01-preview' = {
  parent: account
  name: projectName
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    displayName: projectName
    description: 'Read-only Intune assistant agent project'
  }
}

output id string = project.id
output name string = project.name
output endpoint string = project.properties.endpoints['AI Foundry API']
output principalId string = project.identity.principalId
