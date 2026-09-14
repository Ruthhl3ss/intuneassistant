@description('Name of the Foundry account this deployment belongs to.')
param accountName string

@description('Name given to the model deployment (used as the deployment/model identifier the agent references).')
param deploymentName string = 'gpt-4.1-mini'

@description('Underlying model name as published in the Foundry model catalog.')
param modelName string = 'gpt-4.1-mini'

@description('Model version. Pin explicitly; do not track "latest" in production. Verify current lifecycle status at https://learn.microsoft.com/azure/foundry/openai/concepts/model-retirement-schedule before deploying — Azure rejects deployments of models in "Deprecated" lifecycle (this bit gpt-4o-mini 2024-07-18, replaced here with gpt-4.1-mini, "Legacy" lifecycle as of 2026-09).')
param modelVersion string = '2025-04-14'

@description('Deployment SKU capacity (thousands of tokens per minute, per the Foundry quota model).')
param capacity int = 20

resource account 'Microsoft.CognitiveServices/accounts@2025-04-01-preview' existing = {
  name: accountName
}

resource deployment 'Microsoft.CognitiveServices/accounts/deployments@2025-04-01-preview' = {
  parent: account
  name: deploymentName
  sku: {
    name: 'GlobalStandard'
    capacity: capacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: modelName
      version: modelVersion
    }
  }
}

output name string = deployment.name
