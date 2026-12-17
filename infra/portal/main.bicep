targetScope = 'resourceGroup'

var tools = loadJsonContent('../../.devcontainer/devcontainer.json').features
var platformSettings = loadJsonContent('../../config/settings.json').data

@description('Short environment name, using lowercase letters, digits and hyphens; start with a letter.')
@minLength(1)
@maxLength(20)
param environmentName string = 'ethel'

@description('Region for the application and its data, including PostgreSQL. Separate from the resource group metadata location in Project details.')
param applicationRegion string

@description('Region for Foundry and the model deployments. Verify model availability and quota separately from the application region.')
param aiRegion string

@description('PostgreSQL administrator password: 12-128 characters, with upper/lowercase letters, digits and symbols. Use the SAME password when retrying this environment. This is NOT the App login password.')
@secure()
@minLength(12)
@maxLength(128)
param postgresAdminPassword string

@description('Leave as initial for a new deployment. Change only after inspecting a failed rollout and its release lock, or when deliberately repeating a release.')
param rolloutId string = 'initial'

@description('Dev/test only. Creates billable resources, builds images, calls models, registers providers and the subscription-wide AKS DefaultDomainPreview, grants the administrator Foundry User on the project, and exposes EthelApp over public HTTPS. Review source licenses.')
@allowed([
  'I agree'
])
param deploymentConsent string

var token = uniqueString(resourceGroup().id, environmentName)
var administratorObjectId = deployer().objectId
var runnerLocation = platformSettings.DEFAULT_AZURE_LOCATION
// The generator embeds the immutable azEthel commit; it isn't a form input.
var sourceRevision = ''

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
    location: applicationRegion
    aiLocation: aiRegion
    kubernetesVersion: platformSettings.DEFAULT_AKS_KUBERNETES_VERSION
    enableManagedHttps: true
    grantFoundryUserRole: true
    clusterAdminPrincipalId: administratorObjectId
    postgresVersion: platformSettings.DEFAULT_POSTGRES_VERSION
    postgresSkuName: platformSettings.DEFAULT_POSTGRES_SKU_NAME
    postgresSkuTier: platformSettings.DEFAULT_POSTGRES_SKU_TIER
    provisionPostgres: 'true'
    postgresAdminPassword: postgresAdminPassword
    embeddingDeploymentName: platformSettings.DEFAULT_AZURE_AI_EMBEDDING_DEPLOYMENT_NAME
    embeddingModelName: platformSettings.DEFAULT_AZURE_AI_EMBEDDING_MODEL_NAME
    embeddingModelVersion: platformSettings.DEFAULT_AZURE_AI_EMBEDDING_MODEL_VERSION
    embeddingSkuName: platformSettings.DEFAULT_AZURE_AI_EMBEDDING_SKU_NAME
    embeddingCapacity: int(platformSettings.DEFAULT_AZURE_AI_EMBEDDING_CAPACITY)
    inferenceDeploymentName: platformSettings.DEFAULT_AZURE_AI_INFERENCE_DEPLOYMENT_NAME
    inferenceModelName: platformSettings.DEFAULT_AZURE_AI_INFERENCE_MODEL_NAME
    inferenceModelVersion: platformSettings.DEFAULT_AZURE_AI_INFERENCE_MODEL_VERSION
    inferenceSkuName: platformSettings.DEFAULT_AZURE_AI_INFERENCE_SKU_NAME
    inferenceCapacity: int(platformSettings.DEFAULT_AZURE_AI_INFERENCE_CAPACITY)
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
