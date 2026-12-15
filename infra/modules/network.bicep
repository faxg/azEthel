targetScope = 'resourceGroup'

@description('Azure region for the virtual network.')
param location string

@description('Unique, non-secret resource naming token.')
@minLength(1)
@maxLength(40)
param nameToken string

@description('Whether PostgreSQL is included in this deployment.')
param provisionPostgres bool

@description('Tags applied to resources.')
param tags object = {}

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: 'vnet-${nameToken}'
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [
        '10.77.0.0/16'
      ]
    }
    subnets: [
      {
        name: 'aks-api'
        properties: {
          addressPrefix: '10.77.0.0/28'
          delegations: [
            {
              name: 'aks-apiserver'
              properties: {
                serviceName: 'Microsoft.ContainerService/managedClusters'
              }
            }
          ]
        }
      }
      {
        name: 'aks-system'
        properties: {
          addressPrefix: '10.77.0.64/26'
        }
      }
      {
        name: 'aks-user'
        properties: {
          addressPrefix: '10.77.1.0/24'
        }
      }
      {
        name: 'postgres'
        properties: {
          addressPrefix: '10.77.2.0/27'
          delegations: [
            {
              name: 'postgres-flexible'
              properties: {
                serviceName: 'Microsoft.DBforPostgreSQL/flexibleServers'
              }
            }
          ]
          serviceEndpoints: [
            {
              service: 'Microsoft.Storage'
            }
          ]
        }
      }
    ]
  }
}

resource postgresDns 'Microsoft.Network/privateDnsZones@2024-06-01' = if (provisionPostgres) {
  name: 'azethel.${uniqueString(resourceGroup().id)}.postgres.database.azure.com'
  location: 'global'
  tags: tags
}

resource postgresDnsLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = if (provisionPostgres) {
  parent: postgresDns
  name: 'aks-network'
  location: 'global'
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: vnet.id
    }
  }
}

output vnetId string = vnet.id
output apiSubnetId string = '${vnet.id}/subnets/aks-api'
output systemSubnetId string = '${vnet.id}/subnets/aks-system'
output userSubnetId string = '${vnet.id}/subnets/aks-user'
output postgresSubnetId string = '${vnet.id}/subnets/postgres'
output postgresDnsZoneId string = provisionPostgres ? postgresDns!.id : ''
output postgresDnsLinkId string = provisionPostgres ? postgresDnsLink!.id : ''
