targetScope = 'resourceGroup'

@description('azd environment name.')
@minLength(1)
@maxLength(20)
param environmentName string

@description('Application and data region explicitly selected in the azd environment.')
param location string

@description('Independent Foundry and model deployment region.')
param aiLocation string

@description('Explicit currently supported Kubernetes major.minor selected by the operator.')
param kubernetesVersion string

@description('Object ID of the current deployment identity, granted Foundry access and, by default, cluster-scoped Kubernetes administration.')
@minLength(36)
@maxLength(36)
param clusterAdminPrincipalId string

@description('Optional Entra object ID to grant AKS administration instead of the deployment identity.')
@maxLength(36)
param clusterAdminPrincipalIdOverride string = ''

@description('Explicitly selected PostgreSQL version, SKU, and tier; no silent sizing default.')
param postgresVersion string
param postgresSkuName string
@allowed([
  'Burstable'
  'GeneralPurpose'
  'MemoryOptimized'
])
param postgresSkuTier string

@description('Foundry model deployment names, versions, SKUs and capacities.')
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

@description('Internal provisioning switch managed by azethel provision; use --skip-postgres to omit the server.')
@allowed([
  'false'
  'true'
])
param provisionPostgres string = 'false'

@description('PostgreSQL administrator password read from an azd Key Vault secret reference.')
@secure()
param postgresAdminPassword string = ''

@description('Tags applied to all resources.')
param tags object = {
  project: 'azethel'
  environment: environmentName
}

var nameToken = toLower('${take(replace(environmentName, '-', ''), 5)}${uniqueString(resourceGroup().id, environmentName)}')

module network 'modules/network.bicep' = {
  name: 'network'
  params: {
    location: location
    nameToken: nameToken
    provisionPostgres: provisionPostgres == 'true'
    tags: tags
  }
}

module shared 'modules/shared.bicep' = {
  name: 'shared'
  params: {
    location: location
    nameToken: nameToken
    tags: tags
  }
}

module identities 'modules/identities.bicep' = {
  name: 'identities'
  params: {
    nameToken: nameToken
    vnetId: network.outputs.vnetId
    vaultId: shared.outputs.vaultId
    storageId: shared.outputs.storageId
    registryId: shared.outputs.registryId
  }
}

module foundry 'modules/foundry.bicep' = {
  name: 'foundry'
  params: {
    aiLocation: aiLocation
    networkLocation: location
    nameToken: nameToken
    adminPrincipalId: toLower(clusterAdminPrincipalId)
    vnetId: network.outputs.vnetId
    privateEndpointSubnetId: network.outputs.userSubnetId
    embeddingDeploymentName: embeddingDeploymentName
    embeddingModelName: embeddingModelName
    embeddingModelVersion: embeddingModelVersion
    embeddingSkuName: embeddingSkuName
    embeddingCapacity: embeddingCapacity
    inferenceDeploymentName: inferenceDeploymentName
    inferenceModelName: inferenceModelName
    inferenceModelVersion: inferenceModelVersion
    inferenceSkuName: inferenceSkuName
    inferenceCapacity: inferenceCapacity
    tags: tags
  }
}

module aks 'modules/aks.bicep' = {
  name: 'aks'
  params: {
    clusterName: 'aks-${nameToken}'
    location: location
    kubernetesVersion: kubernetesVersion
    clusterAdminPrincipalId: toLower(empty(clusterAdminPrincipalIdOverride) ? clusterAdminPrincipalId : clusterAdminPrincipalIdOverride)
    apiSubnetId: network.outputs.apiSubnetId
    systemSubnetId: network.outputs.systemSubnetId
    userSubnetId: network.outputs.userSubnetId
    clusterIdentityId: identities.outputs.clusterIdentityId
    kubeletIdentityId: identities.outputs.kubeletIdentityId
    logAnalyticsWorkspaceId: shared.outputs.workspaceId
    tags: tags
  }
}

module postgres 'modules/postgres.bicep' = if (provisionPostgres == 'true') {
  name: 'postgres'
  params: {
    location: location
    serverName: 'pg-${nameToken}'
    postgresVersion: postgresVersion
    skuName: postgresSkuName
    skuTier: postgresSkuTier
    administratorPassword: postgresAdminPassword
    delegatedSubnetId: network.outputs.postgresSubnetId
    privateDnsZoneId: network.outputs.postgresDnsZoneId
    bootstrapIdentityName: identities.outputs.bootstrapIdentityName
    bootstrapIdentityPrincipalId: identities.outputs.bootstrapIdentityPrincipalId
    tags: tags
  }
}

resource runtimeIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = {
  name: 'id-runtime-${nameToken}'
}

resource bootstrapIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = {
  name: 'id-bootstrap-${nameToken}'
}

resource runtimeFederatedCredential 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials@2023-01-31' = {
  name: 'ethel-runtime'
  parent: runtimeIdentity
  properties: {
    issuer: aks.outputs.oidcIssuerUrl
    subject: 'system:serviceaccount:ethel:ethel-runtime'
    audiences: [
      'api://AzureADTokenExchange'
    ]
  }
}

resource bootstrapFederatedCredential 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials@2023-01-31' = {
  name: 'ethel-bootstrap'
  parent: bootstrapIdentity
  properties: {
    issuer: aks.outputs.oidcIssuerUrl
    subject: 'system:serviceaccount:ethel:ethel-bootstrap'
    audiences: [
      'api://AzureADTokenExchange'
    ]
  }
}

output AKS_CLUSTER_NAME string = aks.outputs.clusterName
output AKS_CLUSTER_ID string = aks.outputs.clusterId
output ACR_NAME string = shared.outputs.registryName
output ACR_LOGIN_SERVER string = shared.outputs.registryLoginServer
output KEY_VAULT_NAME string = shared.outputs.vaultName
output KEY_VAULT_ID string = shared.outputs.vaultId
output STORAGE_ACCOUNT_NAME string = shared.outputs.storageName
output DOCUMENT_CONTAINER_NAME string = shared.outputs.documentContainerName
output POSTGRES_SERVER_NAME string = provisionPostgres == 'true' ? 'pg-${nameToken}' : ''
output POSTGRES_FQDN string = provisionPostgres == 'true' ? 'pg-${nameToken}.postgres.database.azure.com' : ''
output RUNTIME_IDENTITY_CLIENT_ID string = identities.outputs.runtimeIdentityClientId
output BOOTSTRAP_IDENTITY_CLIENT_ID string = identities.outputs.bootstrapIdentityClientId
output AI_ACCOUNT_ID string = foundry.outputs.foundryAccountId
output AI_ACCOUNT_NAME string = foundry.outputs.foundryAccountName
output AI_ACCOUNT_ENDPOINT string = foundry.outputs.foundryAccountEndpoint
output AI_PROJECT_ID string = foundry.outputs.foundryProjectId
output AI_PROJECT_NAME string = foundry.outputs.foundryProjectName
output AI_EMBEDDING_DEPLOYMENT_NAME string = foundry.outputs.embeddingDeploymentName
output AI_INFERENCE_DEPLOYMENT_NAME string = foundry.outputs.inferenceDeploymentName
output AI_PRIVATE_ENDPOINT_ID string = foundry.outputs.privateEndpointId
