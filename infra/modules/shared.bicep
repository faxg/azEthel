targetScope = 'resourceGroup'

@description('Azure region for shared resources.')
param location string

@description('Lowercase alphanumeric naming token, at most 18 characters.')
@minLength(6)
@maxLength(18)
param nameToken string

@description('Tags applied to resources.')
param tags object = {}

var platformSettings = loadJsonContent('../../config/settings.json').data

resource registry 'Microsoft.ContainerRegistry/registries@2025-04-01' = {
  name: 'acr${nameToken}'
  location: location
  tags: tags
  sku: {
    name: platformSettings.ACR_SKU_NAME
  }
  properties: {
    adminUserEnabled: false
    anonymousPullEnabled: false
    publicNetworkAccess: 'Enabled'
  }
}

resource vault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: 'kv-${nameToken}'
  location: location
  tags: tags
  properties: {
    tenantId: tenant().tenantId
    sku: {
      family: 'A'
      name: platformSettings.KEY_VAULT_SKU_NAME
    }
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 7
    ...(platformSettings.KEY_VAULT_ENABLE_PURGE_PROTECTION == 'true' ? { enablePurgeProtection: true } : {})
    enabledForTemplateDeployment: true
    publicNetworkAccess: 'Enabled'
    accessPolicies: []
  }
}

resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: 'st${nameToken}'
  location: location
  tags: tags
  sku: {
    name: platformSettings.STORAGE_SKU_NAME
  }
  kind: 'StorageV2'
  properties: {
    accessTier: platformSettings.STORAGE_ACCESS_TIER
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    publicNetworkAccess: 'Enabled'
  }
}

resource blobService 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: storage
  name: 'default'
}

resource documents 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  parent: blobService
  name: 'documents'
  properties: {
    publicAccess: 'None'
  }
}

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'law-${nameToken}'
  location: location
  tags: tags
  properties: {
    sku: {
      name: platformSettings.LOG_ANALYTICS_SKU_NAME
    }
    retentionInDays: 30
    features: {
      enableLogAccessUsingOnlyResourcePermissions: true
    }
    publicNetworkAccessForIngestion: 'Enabled'
    publicNetworkAccessForQuery: 'Enabled'
  }
}

output registryId string = registry.id
output registryName string = registry.name
output registryLoginServer string = registry.properties.loginServer
output vaultId string = vault.id
output vaultName string = vault.name
output storageId string = storage.id
output storageName string = storage.name
output documentContainerName string = documents.name
output workspaceId string = workspace.id
