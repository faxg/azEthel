targetScope = 'resourceGroup'

@description('AKS Automatic cluster name.')
@minLength(1)
@maxLength(63)
param clusterName string

@description('Azure region for the cluster.')
param location string

@description('Currently supported Kubernetes major.minor version explicitly selected by preflight.')
param kubernetesVersion string

@description('Enable AKS managed Gateway API and the subscription-preview aksapp.io default domain.')
param enableManagedHttps bool = false

@description('Entra object ID to grant cluster administration.')
param clusterAdminPrincipalId string

@description('Resource IDs for VNet subnets and the AKS control-plane/kubelet identities.')
param apiSubnetId string
param systemSubnetId string
param userSubnetId string
param clusterIdentityId string
param kubeletIdentityId string

@description('Log Analytics workspace for Container Insights.')
param logAnalyticsWorkspaceId string

@description('Tags applied to resources.')
param tags object = {}

var platformSettings = loadJsonContent('../../config/settings.json').data

resource cluster 'Microsoft.ContainerService/managedClusters@2026-06-02-preview' = {
  name: clusterName
  location: location
  tags: tags
  sku: {
    name: platformSettings.AKS_SKU_NAME
    tier: platformSettings.AKS_SKU_TIER
  }
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${clusterIdentityId}': {}
    }
  }
  properties: {
    kubernetesVersion: kubernetesVersion
    enableRBAC: true
    disableLocalAccounts: true
    aadProfile: {
      managed: true
      enableAzureRBAC: true
    }
    apiServerAccessProfile: {
      subnetId: apiSubnetId
    }
    hostedSystemProfile: {
      systemNodeSubnetID: systemSubnetId
      nodeSubnetID: userSubnetId
    }
    identityProfile: {
      kubeletidentity: {
        resourceId: kubeletIdentityId
      }
    }
    networkProfile: {
      networkPlugin: 'azure'
      networkPluginMode: 'overlay'
      networkDataplane: 'cilium'
      outboundType: 'loadBalancer'
      podCidr: '10.244.0.0/16'
      serviceCidr: '10.0.0.0/16'
      dnsServiceIP: '10.0.0.10'
    }
    nodeProvisioningProfile: {
      mode: 'Auto'
    }
    ...(enableManagedHttps ? {
      ingressProfile: {
        gatewayAPI: {
          installation: 'Standard'
        }
        webAppRouting: {
          enabled: true
          defaultDomain: {
            enabled: true
          }
          nginx: {
            defaultIngressControllerType: 'None'
          }
          gatewayAPIImplementations: {
            appRoutingIstio: {
              mode: 'Enabled'
            }
          }
        }
      }
    } : {})
    addonProfiles: {
      azureKeyvaultSecretsProvider: {
        enabled: true
        config: {
          enableSecretRotation: 'true'
        }
      }
    }
    oidcIssuerProfile: {
      enabled: true
    }
    securityProfile: {
      workloadIdentity: {
        enabled: true
      }
    }
    azureMonitorProfile: {
      containerInsights: {
        enabled: true
        logAnalyticsWorkspaceResourceId: logAnalyticsWorkspaceId
      }
    }
  }
}

var clusterAdminRole = 'b1ff04bb-8a4e-4dc4-8eb5-8693973ce19b'

resource clusterAdminAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(cluster.id, clusterAdminPrincipalId, clusterAdminRole)
  scope: cluster
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', clusterAdminRole)
    principalId: clusterAdminPrincipalId
  }
}

output clusterId string = cluster.id
output clusterName string = cluster.name
output clusterAdminPrincipalId string = clusterAdminAssignment.properties.principalId
output oidcIssuerUrl string = cluster.properties.oidcIssuerProfile.issuerURL
