targetScope = 'resourceGroup'

@description('Azure region for PostgreSQL.')
param location string

@description('PostgreSQL resource name.')
@minLength(3)
@maxLength(63)
param serverName string

@description('Currently supported PostgreSQL major version, selected and verified by preflight.')
param postgresVersion string

@description('PostgreSQL compute SKU and tier explicitly selected by the operator.')
param skuName string
@allowed([
  'Burstable'
  'GeneralPurpose'
  'MemoryOptimized'
])
param skuTier string

@description('Administrator password supplied from the azd Key Vault secret reference.')
@secure()
param administratorPassword string

@description('Resource IDs for delegated subnet and linked private DNS zone.')
param delegatedSubnetId string
param privateDnsZoneId string

@description('Bootstrap user-assigned managed identity display name and Entra object ID.')
param bootstrapIdentityName string
param bootstrapIdentityPrincipalId string

@description('Tags applied to resources.')
param tags object = {}

var platformSettings = loadJsonContent('../../config/settings.json').data

resource server 'Microsoft.DBforPostgreSQL/flexibleServers@2025-08-01' = {
  name: serverName
  location: location
  tags: tags
  sku: {
    name: skuName
    tier: skuTier
  }
  properties: {
    administratorLogin: 'azetheladmin'
    administratorLoginPassword: administratorPassword
    version: postgresVersion
    authConfig: {
      activeDirectoryAuth: 'Enabled'
      passwordAuth: 'Enabled'
      tenantId: tenant().tenantId
    }
    backup: {
      backupRetentionDays: 7
      geoRedundantBackup: 'Disabled'
    }
    storage: {
      storageSizeGB: int(platformSettings.POSTGRES_STORAGE_GB)
    }
    network: {
      delegatedSubnetResourceId: delegatedSubnetId
      privateDnsZoneArmResourceId: privateDnsZoneId
      publicNetworkAccess: 'Disabled'
    }
    highAvailability: {
      mode: 'Disabled'
    }
  }
}

resource bootstrapAdministrator 'Microsoft.DBforPostgreSQL/flexibleServers/administrators@2025-08-01' = {
  parent: server
  name: bootstrapIdentityPrincipalId
  properties: {
    principalName: bootstrapIdentityName
    principalType: 'ServicePrincipal'
    tenantId: tenant().tenantId
  }
}

output serverId string = server.id
output serverName string = server.name
output fqdn string = server.properties.fullyQualifiedDomainName
output bootstrapAdministratorId string = bootstrapAdministrator.id
