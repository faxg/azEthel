targetScope = 'resourceGroup'

@description('Region for the Foundry account and its model deployments.')
param aiLocation string

@description('Region containing the AKS VNet and private endpoint subnet.')
param networkLocation string

@description('Unique, non-secret resource naming token.')
@minLength(1)
@maxLength(40)
param nameToken string

@description('Entra object ID of the deployment identity to grant model access.')
param adminPrincipalId string

@description('Grant the deployment identity Foundry User on the project.')
param grantFoundryUserRole bool = true

@description('AKS VNet resource ID and existing nondelegated application subnet.')
param vnetId string
param privateEndpointSubnetId string

@description('Model deployment names, model versions, SKUs and capacities.')
param embeddingDeploymentName string
param embeddingModelName string
param embeddingModelVersion string
param embeddingSkuName string
param embeddingCapacity int
param inferenceDeploymentName string
param inferenceModelName string
param inferenceModelVersion string
param inferenceSkuName string
param inferenceCapacity int

@description('Tags applied to resources.')
param tags object = {}

var accountName = 'ai${nameToken}'
var projectName = 'ethel'
var openAIUserRole = '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd'
var foundryUserRole = '53ca6127-db72-4b80-b1b0-d745d6d5456d'
var privateDnsZoneNames = [
  'privatelink.openai.azure.com'
]

resource account 'Microsoft.CognitiveServices/accounts@2026-09-01' = {
  name: accountName
  location: aiLocation
  kind: 'AIServices'
  sku: {
    name: 'S0'
  }
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    customSubDomainName: accountName
    allowProjectManagement: true
    disableLocalAuth: false
    publicNetworkAccess: 'Disabled'
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'None'
    }
  }
}

resource adminOpenAIUserAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(account.id, adminPrincipalId, openAIUserRole)
  scope: account
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', openAIUserRole)
    principalId: adminPrincipalId
  }
}

resource project 'Microsoft.CognitiveServices/accounts/projects@2026-09-01' = {
  parent: account
  name: projectName
  location: aiLocation
  // Keep the project update from racing other Foundry account operations.
  dependsOn: [
    privateEndpoint
  ]
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    displayName: 'azEthel'
    description: 'Development project for the azEthel model deployments.'
  }
}

resource adminFoundryUserAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (grantFoundryUserRole) {
  name: guid(project.id, adminPrincipalId, foundryUserRole)
  scope: project
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', foundryUserRole)
    principalId: adminPrincipalId
  }
}

resource embeddingDeployment 'Microsoft.CognitiveServices/accounts/deployments@2026-09-01' = {
  parent: account
  name: embeddingDeploymentName
  sku: {
    name: embeddingSkuName
    capacity: embeddingCapacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: embeddingModelName
      version: embeddingModelVersion
    }
  }
}

resource inferenceDeployment 'Microsoft.CognitiveServices/accounts/deployments@2026-09-01' = {
  parent: account
  name: inferenceDeploymentName
  dependsOn: [
    embeddingDeployment
  ]
  sku: {
    name: inferenceSkuName
    capacity: inferenceCapacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: inferenceModelName
      version: inferenceModelVersion
    }
  }
}

resource privateDnsZones 'Microsoft.Network/privateDnsZones@2024-06-01' = [for zoneName in privateDnsZoneNames: {
  name: zoneName
  location: 'global'
  tags: tags
}]

resource privateDnsLinks 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = [for (zoneName, index) in privateDnsZoneNames: {
  parent: privateDnsZones[index]
  name: 'aks-network'
  location: 'global'
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: vnetId
    }
  }
}]

resource privateEndpoint 'Microsoft.Network/privateEndpoints@2024-05-01' = {
  name: 'pe-ai-${nameToken}'
  location: networkLocation
  // Model updates can put the Foundry account back into Accepted.
  dependsOn: [
    inferenceDeployment
  ]
  tags: tags
  properties: {
    subnet: {
      id: privateEndpointSubnetId
    }
    privateLinkServiceConnections: [
      {
        name: 'foundry-account'
        properties: {
          privateLinkServiceId: account.id
          groupIds: [
            'account'
          ]
        }
      }
    ]
  }
}

resource privateDnsZoneGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-05-01' = {
  parent: privateEndpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [for (zoneName, index) in privateDnsZoneNames: {
      name: replace(replace(zoneName, '.', '-'), 'privatelink-', '')
      properties: {
        privateDnsZoneId: privateDnsZones[index].id
      }
    }]
  }
}

output foundryAccountId string = account.id
output foundryAccountName string = account.name
output foundryAccountEndpoint string = 'https://${account.name}.openai.azure.com/'
output foundryProjectId string = project.id
output foundryProjectName string = project.name
output embeddingDeploymentId string = embeddingDeployment.id
output inferenceDeploymentId string = inferenceDeployment.id
output embeddingDeploymentName string = embeddingDeployment.name
output inferenceDeploymentName string = inferenceDeployment.name
output privateEndpointId string = privateEndpoint.id
output privateDnsZoneGroupId string = privateDnsZoneGroup.id
output privateDnsZoneIds array = [for (zoneName, index) in privateDnsZoneNames: privateDnsZones[index].id]
output privateDnsLinkIds array = [for (zoneName, index) in privateDnsZoneNames: privateDnsLinks[index].id]
