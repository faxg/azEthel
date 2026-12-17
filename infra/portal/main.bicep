targetScope = 'resourceGroup'

var tools = loadJsonContent('../../.devcontainer/devcontainer.json').features

@description('Required consent: this bills Azure infrastructure, ACR builds and model checks, registers providers and the subscription-wide AKS DefaultDomainPreview, and exposes EthelApp over public HTTPS. Dev/test only; review source licenses.')
@allowed([
  'I agree'
])
param deploymentConsent string

@description('Short environment name, using lowercase letters, digits and hyphens; start with a letter.')
@minLength(1)
@maxLength(20)
param environmentName string = 'ethel'

@description('Application/data region. Service availability and quota must be checked separately.')
@metadata({ sharedDefault: 'DEFAULT_AZURE_LOCATION' })
param location string

@description('Independent Foundry/model region. Verify model availability and quota before deploying.')
@metadata({ sharedDefault: 'DEFAULT_AZURE_AI_LOCATION' })
param aiLocation string

@description('Your Entra user object ID (not application/client ID). Grants AKS administration and Key Vault secret read access, including the generated App password.')
@minLength(36)
@maxLength(36)
param administratorObjectId string

@description('PostgreSQL administrator password: 12-128 characters, with upper/lowercase letters, digits and symbols. Use the SAME password when retrying this environment. This is NOT the App login password.')
@secure()
@minLength(12)
@maxLength(128)
param postgresAdminPassword string

@description('Supported AKS version for the selected region.')
@metadata({ sharedDefault: 'DEFAULT_AKS_KUBERNETES_VERSION' })
param kubernetesVersion string

@metadata({ sharedDefault: 'DEFAULT_POSTGRES_VERSION' })
param postgresVersion string
@metadata({ sharedDefault: 'DEFAULT_POSTGRES_SKU_NAME' })
param postgresSkuName string
@allowed([
  'Burstable'
  'GeneralPurpose'
  'MemoryOptimized'
])
@metadata({ sharedDefault: 'DEFAULT_POSTGRES_SKU_TIER' })
param postgresSkuTier string

@metadata({ sharedDefault: 'DEFAULT_AZURE_AI_EMBEDDING_DEPLOYMENT_NAME' })
param embeddingDeploymentName string
@metadata({ sharedDefault: 'DEFAULT_AZURE_AI_EMBEDDING_MODEL_NAME' })
param embeddingModelName string
@metadata({ sharedDefault: 'DEFAULT_AZURE_AI_EMBEDDING_MODEL_VERSION' })
param embeddingModelVersion string
@metadata({ sharedDefault: 'DEFAULT_AZURE_AI_EMBEDDING_SKU_NAME' })
param embeddingSkuName string
@minValue(1)
@metadata({ sharedDefault: 'DEFAULT_AZURE_AI_EMBEDDING_CAPACITY' })
param embeddingCapacity int
@metadata({ sharedDefault: 'DEFAULT_AZURE_AI_INFERENCE_DEPLOYMENT_NAME' })
param inferenceDeploymentName string
@metadata({ sharedDefault: 'DEFAULT_AZURE_AI_INFERENCE_MODEL_NAME' })
param inferenceModelName string
@metadata({ sharedDefault: 'DEFAULT_AZURE_AI_INFERENCE_MODEL_VERSION' })
param inferenceModelVersion string
@metadata({ sharedDefault: 'DEFAULT_AZURE_AI_INFERENCE_SKU_NAME' })
param inferenceSkuName string
@minValue(1)
@metadata({ sharedDefault: 'DEFAULT_AZURE_AI_INFERENCE_CAPACITY' })
param inferenceCapacity int

@description('Immutable azEthel source commit. Filled and restricted by scripts/build-portal.sh; never use a branch or tag.')
param sourceRevision string

@description('Change only after inspecting a failed rollout and its release lock, or when deliberately repeating a release. Unchanged successful scripts are not rerun.')
param rolloutId string = 'initial'

@description('Region for the temporary deployment-script containers; must support Azure Container Instances.')
@metadata({ sharedDefault: 'DEFAULT_AZURE_LOCATION' })
param runnerLocation string

var token = uniqueString(resourceGroup().id, environmentName)

resource runnerIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'id-portal-${token}'
  location: runnerLocation
}

resource contributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, runnerIdentity.id, 'portal-contributor')
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'b24988ac-6180-42a0-ab88-20f7382dd24c')
    principalId: runnerIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

module registrationAccess 'registration-access.bicep' = {
  name: 'portal-registration-${token}'
  scope: subscription()
  params: {
    principalId: runnerIdentity.properties.principalId
    identityId: runnerIdentity.id
  }
}

resource prerequisites 'Microsoft.Resources/deploymentScripts@2023-08-01' = {
  name: 'azethel-portal-prerequisites'
  location: runnerLocation
  kind: 'AzureCLI'
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${runnerIdentity.id}': {}
    }
  }
  dependsOn: [
    registrationAccess
    contributor
  ]
  properties: {
    azCliVersion: '2.89.1'
    timeout: 'PT1H'
    retentionInterval: 'P1D'
    cleanupPreference: 'OnSuccess'
    forceUpdateTag: rolloutId
    environmentVariables: [
      { name: 'DEPLOYMENT_CONSENT', value: deploymentConsent }
      { name: 'SUBSCRIPTION_ID', value: subscription().subscriptionId }
      { name: 'ENVIRONMENT_NAME', value: environmentName }
    ]
    scriptContent: loadTextContent('../../scripts/portal-prerequisites.sh')
  }
}

module foundation '../main.bicep' = {
  name: 'portal-foundation'
  dependsOn: [
    prerequisites
  ]
  params: {
    environmentName: environmentName
    location: location
    aiLocation: aiLocation
    kubernetesVersion: kubernetesVersion
    clusterAdminPrincipalId: administratorObjectId
    postgresVersion: postgresVersion
    postgresSkuName: postgresSkuName
    postgresSkuTier: postgresSkuTier
    provisionPostgres: 'true'
    postgresAdminPassword: postgresAdminPassword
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
  }
}

module workloadAccess 'workload-access.bicep' = {
  name: 'portal-workload-access'
  params: {
    runnerPrincipalId: runnerIdentity.properties.principalId
    administratorObjectId: administratorObjectId
    clusterName: foundation.outputs.AKS_CLUSTER_NAME
    vaultName: foundation.outputs.KEY_VAULT_NAME
    foundryName: foundation.outputs.AI_ACCOUNT_NAME
    postgresAdminPassword: postgresAdminPassword
  }
}

resource rollout 'Microsoft.Resources/deploymentScripts@2023-08-01' = {
  name: 'azethel-portal-rollout'
  location: runnerLocation
  kind: 'AzureCLI'
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${runnerIdentity.id}': {}
    }
  }
  dependsOn: [
    workloadAccess
    contributor
  ]
  properties: {
    azCliVersion: '2.89.1'
    timeout: 'PT4H'
    retentionInterval: 'P1D'
    cleanupPreference: 'OnSuccess'
    forceUpdateTag: rolloutId
    environmentVariables: [
      { name: 'SUBSCRIPTION_ID', value: subscription().subscriptionId }
      { name: 'TENANT_ID', value: tenant().tenantId }
      { name: 'RESOURCE_GROUP', value: resourceGroup().name }
      { name: 'ENVIRONMENT_NAME', value: environmentName }
      { name: 'FOUNDATION_DEPLOYMENT', value: foundation.name }
      { name: 'RUNNER_CLIENT_ID', value: runnerIdentity.properties.clientId }
      { name: 'SOURCE_REVISION', value: sourceRevision }
      { name: 'AZD_VERSION', value: tools['ghcr.io/azure/azure-dev/azd:0.2.0'].version }
      { name: 'KUBECTL_VERSION', value: tools['ghcr.io/devcontainers/features/kubectl-helm-minikube:1.3.2'].version }
    ]
    scriptContent: loadTextContent('../../scripts/portal-deploy.sh')
  }
}

output APP_URL string = rollout.properties.outputs.appUrl
output ADMIN_USERNAME string = rollout.properties.outputs.adminUsername
#disable-next-line outputs-should-not-contain-secrets // Portal navigation link only; never the password.
output ADMIN_PASSWORD_URL string = rollout.properties.outputs.adminPasswordUrl
output KEY_VAULT_NAME string = foundation.outputs.KEY_VAULT_NAME
output REGISTRATION_ROLE_DEFINITION_ID string = registrationAccess.outputs.roleDefinitionId
output REGISTRATION_ROLE_ASSIGNMENT_ID string = registrationAccess.outputs.roleAssignmentId
