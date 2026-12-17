targetScope = 'subscription'

param principalId string
param identityId string

// Registration is subscription-wide, but this identity cannot deploy resources
// outside the dedicated resource group or grant itself additional permissions.
resource registrationRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' = {
  name: guid(identityId, 'portal-registration')
  properties: {
    roleName: 'azEthel registration ${uniqueString(identityId)}'
    description: 'Register Azure resource providers and AKS preview features for the azEthel Portal deployment.'
    type: 'CustomRole'
    assignableScopes: [
      subscription().id
    ]
    permissions: [
      {
        actions: [
          'Microsoft.Resources/subscriptions/read'
          'Microsoft.Resources/subscriptions/providers/read'
          'Microsoft.Features/providers/features/read'
          'Microsoft.Resources/subscriptions/providers/register/action'
          'Microsoft.Features/providers/features/register/action'
        ]
        notActions: []
        dataActions: []
        notDataActions: []
      }
    ]
  }
}

resource registrationAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(identityId, registrationRole.id)
  properties: {
    principalId: principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: registrationRole.id
  }
}

output roleDefinitionId string = registrationRole.id
output roleAssignmentId string = registrationAssignment.id
