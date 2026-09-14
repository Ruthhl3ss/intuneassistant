@description('Name of the Function App to configure Easy Auth on.')
param functionAppName string

@description('Tenant ID (GUID) issuing tokens.')
param tenantId string

@description('Client ID (appId) of the Entra app registration that represents this Function App (the Easy Auth "registration").')
param appRegistrationClientId string

@description('Application ID URI (audience) that callers must present, e.g. api://<uriName>.')
param allowedAudience string

@description('''
Object IDs (principal IDs) of the identities allowed to call this Function App —
the Foundry account and/or project system-assigned managed identities. Easy Auth's
"specific identities" restriction: only these principals may present a valid token,
even though the token issuer/audience checks would otherwise accept any caller in
the tenant that can obtain a token for this audience.
''')
param allowedPrincipalIds array

resource functionApp 'Microsoft.Web/sites@2024-04-01' existing = {
  name: functionAppName
}

resource authSettings 'Microsoft.Web/sites/config@2024-04-01' = {
  parent: functionApp
  name: 'authsettingsV2'
  properties: {
    platform: {
      enabled: true
    }
    globalValidation: {
      requireAuthentication: true
      unauthenticatedClientAction: 'Return401'
    }
    identityProviders: {
      azureActiveDirectory: {
        enabled: true
        registration: {
          clientId: appRegistrationClientId
          openIdIssuer: 'https://sts.windows.net/${tenantId}/'
        }
        validation: {
          defaultAuthorizationPolicy: {
            allowedPrincipals: {
              identities: allowedPrincipalIds
            }
          }
          allowedAudiences: [
            allowedAudience
          ]
        }
      }
    }
  }
}
