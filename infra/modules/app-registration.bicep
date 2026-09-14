extension microsoftGraphV1

@description('Display name of the Entra application registration that represents the Function App for Easy Auth / OpenAPI tool audience purposes.')
param displayName string

@description('Unique name segment used to build the Application ID URI (api://<uriName>). Must be globally unique within the tenant; the deployment naming token already makes this unique.')
param uriName string

resource app 'Microsoft.Graph/applications@v1.0' = {
  uniqueName: uriName
  displayName: displayName
  signInAudience: 'AzureADMyOrg'
  identifierUris: [
    'api://${uriName}'
  ]
  api: {
    requestedAccessTokenVersion: 2
    oauth2PermissionScopes: [
      {
        id: guid(uriName, 'user_impersonation')
        adminConsentDisplayName: 'Access ${displayName}'
        adminConsentDescription: 'Allows the bearer to call the read-only Intune assistant Function App endpoints.'
        userConsentDisplayName: 'Access ${displayName}'
        userConsentDescription: 'Allows the app to access ${displayName} on your behalf.'
        value: 'user_impersonation'
        type: 'Admin'
        isEnabled: true
      }
    ]
  }
}

resource sp 'Microsoft.Graph/servicePrincipals@v1.0' = {
  appId: app.appId
}

output appId string = app.appId
output objectId string = app.id
output identifierUri string = 'api://${uriName}'
output servicePrincipalId string = sp.id
