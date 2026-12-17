targetScope = 'resourceGroup'

@description('Foundry account containing the project.')
param accountName string

@description('Foundry project receiving the deployment identity role.')
param projectName string

@description('Entra object ID of the deployment identity.')
param adminPrincipalId string

var foundryUserRole = '53ca6127-db72-4b80-b1b0-d745d6d5456d'

resource account 'Microsoft.CognitiveServices/accounts@2026-09-01' existing = {
  name: accountName
}

resource project 'Microsoft.CognitiveServices/accounts/projects@2026-09-01' existing = {
  parent: account
  name: projectName
}

resource adminFoundryUserAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(project.id, adminPrincipalId, foundryUserRole)
  scope: project
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', foundryUserRole)
    principalId: adminPrincipalId
  }
}
