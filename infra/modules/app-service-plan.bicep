@description('Name of the App Service plan.')
param name string

@description('Azure region.')
param location string

@description('Tags applied to the resource.')
param tags object

// Flex Consumption uses SKU name FC1 / tier FlexConsumption on a Linux plan.
resource plan 'Microsoft.Web/serverfarms@2024-04-01' = {
  name: name
  location: location
  tags: tags
  kind: 'functionapp,linux'
  sku: {
    name: 'FC1'
    tier: 'FlexConsumption'
  }
  properties: {
    reserved: true
  }
}

output id string = plan.id
output name string = plan.name
