#!/usr/bin/env bash

# shellcheck source=scripts/deploy-images.sh
source "$root/scripts/deploy-images.sh"
# shellcheck source=scripts/deploy-workloads.sh
source "$root/scripts/deploy-workloads.sh"
# shellcheck source=scripts/deploy-release.sh
source "$root/scripts/deploy-release.sh"

deploy_blockers=()

deploy_block() {
  deploy_blockers+=("$1")
}

deploy_require_target() {
  local key=${1:?} pattern=${2:-} value=${env_values[$1]-}
  [[ -n "$value" ]] || {
    deploy_block "Selected azd environment is missing $key."
    return 1
  }
  if [[ -n "$pattern" ]]; then
    [[ "$value" =~ $pattern ]] || {
      deploy_block "Selected azd environment has an invalid $key."
      return 1
    }
  elif foundry_runtime_value_valid "$key" "$value"; then
    return 0
  else
    deploy_block "Selected azd environment has an invalid $key."
    return 1
  fi
}

deploy_run() {
  local label=$1 seconds=$2 destination=$3
  shift 3
  local RUN_TITLE=$label
  run_capture "$destination" "$seconds" "$@"
}

deploy_check_managed_domain() {
  local value command
  if ! deploy_run 'Checking the managed public domain' 60 "$work/deploy-domain" az aks approuting defaultdomain show \
    --name "${env_values[AKS_CLUSTER_NAME]}" --resource-group "${env_values[AZURE_RESOURCE_GROUP]}" \
    --subscription "${env_values[AZURE_SUBSCRIPTION_ID]}" --query domainName --output tsv --only-show-errors; then
    printf -v command 'AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no az aks approuting defaultdomain show --name %q --resource-group %q --subscription %q --query domainName --output tsv' \
      "${env_values[AKS_CLUSTER_NAME]}" "${env_values[AZURE_RESOURCE_GROUP]}" "${env_values[AZURE_SUBSCRIPTION_ID]}"
    deploy_block "Cannot verify the managed aksapp.io domain: $RUN_ERROR See docs/workload-runbook.md for preview prerequisites. Run: $command"
    return 1
  fi
  value=$(<"$work/deploy-domain")
  deploy_managed_domain_valid "$value" ||
    { deploy_block 'AKS did not return a valid managed aksapp.io domain; see docs/workload-runbook.md for preview prerequisites.'; return 1; }
}

deploy_check_scope() {
  local uuid='[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}'
  [[ -n "${env_values[AZURE_ENV_NAME]-}" ]] || deploy_block 'Select a saved azd environment.'
  deploy_require_target AZURE_SUBSCRIPTION_ID "^$uuid$" || true
  deploy_require_target AZURE_TENANT_ID || true
  [[ "${env_values[AZURE_RESOURCE_GROUP]-}" =~ ^[A-Za-z0-9._()-]{1,90}$ ]] ||
    deploy_block 'The saved azd environment has no valid resource-group target.'
  [[ ${#deploy_blockers[@]} == 0 ]]
}

deploy_check_admin_reference() {
  local reference=${env_values[ETHELAPP_ADMIN_PASSWORD]-} secret
  if [[ -z "$reference" ]]; then
    printf '%s\n' 'ethelapp-admin-password' >"$work/deploy-app-admin-secret" ||
      { deploy_block 'Cannot stage the App admin secret name for deployment.'; return 1; }
    return 0
  fi
  if [[ ! "$reference" =~ ^akvs://([[:xdigit:]-]{36})/([A-Za-z0-9-]{1,24})/([A-Za-z0-9-]{1,127})$ ]]; then
    deploy_block 'ETHELAPP_ADMIN_PASSWORD must be a Key Vault reference, not a local password or invalid value.'
    return 1
  fi
  if [[ "${BASH_REMATCH[1],,}" != "${env_values[AZURE_SUBSCRIPTION_ID],,}" ||
    "${BASH_REMATCH[2],,}" != "${env_values[KEY_VAULT_NAME],,}" ]]; then
    deploy_block 'ETHELAPP_ADMIN_PASSWORD must reference the selected subscription and Key Vault.'
    return 1
  fi
  secret=${BASH_REMATCH[3]}
  case "${secret,,}" in
    ai-provider-api-key|postgres-admin-password|ethelapp-database-url|ethelapp-migration-dsn|\
    ethelapp-session-secret|ethelapp-chatapi-api-key|ethelflow-postgres-dsn|ethelflow-migration-dsn|ethelflow-access-token-secret)
      deploy_block 'ETHELAPP_ADMIN_PASSWORD must use its own Key Vault secret, not another deployment credential.'
      return 1 ;;
  esac
  printf '%s\n' "$secret" >"$work/deploy-app-admin-secret" ||
    { deploy_block 'Cannot stage the App admin secret name for deployment.'; return 1; }
}

deploy_check_account() {
  local subscription=${env_values[AZURE_SUBSCRIPTION_ID]}
  deploy_run 'Verifying Azure CLI target' 30 "$work/deploy-account.json" az account show \
    --subscription "$subscription" --query '{id:id,tenantId:tenantId}' --output json --only-show-errors ||
    { deploy_block "Cannot verify the Azure CLI target: $RUN_ERROR"; return 1; }
  jq -e --arg sub "${subscription,,}" --arg tenant "${env_values[AZURE_TENANT_ID],,}" '
    (.id | ascii_downcase) == $sub and (.tenantId | ascii_downcase) == $tenant
  ' "$work/deploy-account.json" >/dev/null ||
    { deploy_block 'Azure CLI subscription or tenant does not match the saved azd environment.'; return 1; }
}

deploy_read_vault_metadata() {
  local subscription=${env_values[AZURE_SUBSCRIPTION_ID]} group=${env_values[AZURE_RESOURCE_GROUP]}
  local vault=${env_values[KEY_VAULT_NAME]} id
  deploy_run 'Checking the selected Key Vault' 60 "$work/deploy-vault.json" az keyvault show \
    --name "$vault" --resource-group "$group" --subscription "$subscription" \
    --query id --output json --only-show-errors ||
    { deploy_block 'Cannot verify the selected Key Vault in the saved resource group.'; return 1; }
  id=$(jq -r '. // empty' "$work/deploy-vault.json")
  [[ "${id,,}" == "/subscriptions/${subscription,,}/resourcegroups/${group,,}/providers/microsoft.keyvault/vaults/${vault,,}" ]] ||
    { deploy_block 'The saved Key Vault does not resolve inside the selected resource group.'; return 1; }
  deploy_run 'Checking Key Vault metadata' 60 "$work/deploy-secrets.json" az keyvault secret list \
    --vault-name "$vault" --subscription "$subscription" \
    --query '[].{name:name,enabled:attributes.enabled}' --output json --only-show-errors ||
    { deploy_block 'Cannot list selected Key Vault secret metadata.'; return 1; }
}

deploy_admin_state() {
  local secret=$1
  jq -ers --arg name "${secret,,}" '
    if length != 1 or (.[0] | type) != "array" then error("invalid secret list") else .[0] end |
    [.[] | select((.name | ascii_downcase) == $name)] |
    if length == 0 then "missing"
    elif length == 1 and .[0].enabled == true then "enabled"
    else error("disabled or ambiguous secret") end
  ' "$work/deploy-secrets.json" 2>/dev/null
}

deploy_validate_admin_file() {
  local permissions size
  [[ -f "$admin_password_file" && ! -L "$admin_password_file" && -r "$admin_password_file" ]] ||
    die 2 'Admin password override must be a readable regular file (not a symlink).'
  permissions=$(stat -c %a -- "$admin_password_file") ||
    die 2 'Cannot verify admin password file permissions.'
  (( (8#$permissions & 8#077) == 0 )) ||
    die 2 'Admin password file must not be accessible to group or other users.'
  size=$(wc -c <"$admin_password_file")
  (( size >= 8 && size <= 256 )) ||
    die 2 'Admin password must contain 8 to 256 bytes.'
}

deploy_admin_password_file() {
  local target size
  target=$(mktemp "$work/admin-password.XXXXXXXX") || die 1 'Cannot create a private password file.'
  if [[ -n "$admin_password_file" ]]; then
    deploy_validate_admin_file
    cp -- "$admin_password_file" "$target" || die 1 'Cannot copy the admin password into the private workspace.'
  else
    if ! openssl rand -base64 48 | tr -d '\n' >"$target"; then
      die 1 'Cannot generate a random App admin password.'
    fi
  fi
  size=$(wc -c <"$target")
  (( size >= 8 && size <= 256 )) ||
    die 2 'Admin password must contain 8 to 256 bytes.'
  printf '%s\n' "$target"
}

deploy_save_admin_reference() {
  local secret=$1 reference
  reference="akvs://${env_values[AZURE_SUBSCRIPTION_ID]}/${env_values[KEY_VAULT_NAME]}/$secret"
  deploy_run 'Saving the App admin Key Vault reference' 30 "$work/deploy-admin-save.out" \
    azd --cwd "$root" env set ETHELAPP_ADMIN_PASSWORD "$reference" \
    --environment "${env_values[AZURE_ENV_NAME]}" --no-prompt ||
    die 1 "Could not save the App admin reference. $RUN_ERROR Retry the rollout; the existing Key Vault secret will be reused."
  settings_load "${env_values[AZURE_ENV_NAME]}"
  [[ -z "$SETTINGS_ERROR" && "${env_values[ETHELAPP_ADMIN_PASSWORD]-}" == "$reference" ]] ||
    die 1 'Cannot verify the saved App admin reference. Inspect the selected azd environment before retrying.'
}

deploy_prepare_admin() {
  local secret state password_file
  secret=$(<"$work/deploy-app-admin-secret")
  state=$(deploy_admin_state "$secret") ||
    die 1 'The App admin secret metadata is invalid; inspect Key Vault before retrying.'
  [[ "$state" != missing || -z "${env_values[ETHELAPP_ADMIN_PASSWORD]-}" ]] ||
    die 1 'The saved App admin reference points to a missing secret; restore it before retrying.'
  if [[ "$state" == enabled && -n "$admin_password_file" ]]; then
    die 2 'The App admin password already exists. Use --reset-admin-password to change it.'
  fi
  if [[ "$state" == missing ]]; then
    require openssl
    password_file=$(deploy_admin_password_file)
    deploy_run 'Storing the initial App admin password' 60 "$work/deploy-admin-set.out" \
      az keyvault secret set --subscription "${env_values[AZURE_SUBSCRIPTION_ID]}" \
      --vault-name "${env_values[KEY_VAULT_NAME]}" --name "$secret" \
      --file "$password_file" --output none --only-show-errors ||
      die 1 "Could not store the App admin password. $RUN_ERROR Inspect Key Vault before retrying."
    rm -- "$password_file"
  fi
  [[ -n "${env_values[ETHELAPP_ADMIN_PASSWORD]-}" ]] || deploy_save_admin_reference "$secret"
  printf '%s\n' 'PASS - App admin password is stored in the selected Key Vault.'
}

deploy_check_target() {
  local value subscription=${env_values[AZURE_SUBSCRIPTION_ID]-} group=${env_values[AZURE_RESOURCE_GROUP]-}
  local app_admin_secret state
  local uuid='[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}'
  deploy_blockers=()
  deploy_check_scope || return 1

  deploy_require_target AKS_CLUSTER_NAME '^[A-Za-z0-9-]{1,63}$' || true
  deploy_require_target ACR_NAME '^[a-zA-Z0-9]{5,50}$' || true
  deploy_require_target ACR_LOGIN_SERVER '^[A-Za-z0-9-]+\.azurecr\.io$' || true
  deploy_require_target KEY_VAULT_NAME || true
  deploy_require_target POSTGRES_SERVER_NAME '^[a-zA-Z0-9-]{3,63}$' || true
  deploy_require_target POSTGRES_FQDN '^[A-Za-z0-9.-]+\.postgres\.database\.azure\.com$' || true
  deploy_require_target STORAGE_ACCOUNT_NAME '^[a-z0-9]{3,24}$' || true
  deploy_require_target DOCUMENT_CONTAINER_NAME '^[a-z0-9-]{3,63}$' || true
  deploy_require_target BOOTSTRAP_IDENTITY_CLIENT_ID "^$uuid$" || true
  deploy_require_target RUNTIME_IDENTITY_CLIENT_ID || true
  deploy_require_target AI_ACCOUNT_NAME '^[A-Za-z0-9][A-Za-z0-9.-]{1,62}[A-Za-z0-9]$' || true
  deploy_require_target AI_ACCOUNT_ENDPOINT || true
  deploy_require_target AI_EMBEDDING_DEPLOYMENT_NAME || true
  deploy_require_target AI_INFERENCE_DEPLOYMENT_NAME || true
  [[ ${#deploy_blockers[@]} == 0 ]] || return 1

  if deploy_check_admin_reference; then
    app_admin_secret=$(<"$work/deploy-app-admin-secret")
  fi

  deploy_check_account || return 1

  deploy_run 'Checking provisioned AKS cluster' 90 "$work/deploy-aks.json" az aks show \
    --name "${env_values[AKS_CLUSTER_NAME]}" --resource-group "$group" --subscription "$subscription" \
    --query '{id:id,state:provisioningState,power:powerState.code,issuer:oidcIssuerProfile.issuerUrl,oidc:oidcIssuerProfile.enabled,workloadIdentity:securityProfile.workloadIdentity.enabled,keyVaultCSI:addonProfiles.azureKeyvaultSecretsProvider.enabled}' \
    --output json --only-show-errors || { deploy_block 'Cannot read the selected AKS cluster.'; return 1; }
  value=$(jq -r '.id // empty' "$work/deploy-aks.json")
  [[ "${value,,}" == *"/resourcegroups/${group,,}/providers/microsoft.containerservice/managedclusters/${env_values[AKS_CLUSTER_NAME],,}" ]] ||
    deploy_block 'The saved AKS name does not resolve inside the selected resource group.'
  jq -e '.state == "Succeeded" and .power == "Running" and .oidc == true and
    .workloadIdentity == true and .keyVaultCSI == true' "$work/deploy-aks.json" >/dev/null ||
    deploy_block 'AKS must be Running with OIDC, Workload Identity and Key Vault CSI enabled.'
  local issuer identity client_id identity_name
  issuer=$(jq -r '.issuer // empty' "$work/deploy-aks.json")
  deploy_run 'Finding the workload identities' 60 "$work/deploy-identities.json" az identity list \
    --resource-group "$group" --subscription "$subscription" --query '[].{clientId:clientId,name:name}' \
    --output json --only-show-errors ||
    { deploy_block "Cannot verify the selected workload identities: $RUN_ERROR"; return 1; }
  for identity in runtime bootstrap; do
    client_id="${identity^^}_IDENTITY_CLIENT_ID"
    if ! identity_name=$(jq -er --arg client "${env_values[$client_id],,}" '
      [.[] | select((.clientId | ascii_downcase) == $client)] | select(length == 1) | .[0].name
      | select(type == "string" and test("^[A-Za-z0-9][A-Za-z0-9_-]*$"))
    ' "$work/deploy-identities.json"); then
      deploy_block "Cannot resolve the selected $identity identity in the saved resource group."
      continue
    fi
    if ! deploy_run "Verifying $identity federation" 60 "$work/deploy-$identity-federation.json" \
      az identity federated-credential show --identity-name "$identity_name" --name "ethel-$identity" \
      --resource-group "$group" --subscription "$subscription" --output json --only-show-errors ||
      ! jq -e --arg issuer "$issuer" --arg subject "system:serviceaccount:ethel:ethel-$identity" '
        ($issuer | startswith("https://")) and .issuer == $issuer and .subject == $subject and
        .audiences == ["api://AzureADTokenExchange"]
      ' "$work/deploy-$identity-federation.json" >/dev/null; then
      deploy_block "The selected $identity identity is missing the AKS federation binding for ethel-$identity."
    else
      printf '%s\n' "$identity_name" >"$work/deploy-$identity-identity"
    fi
  done

  deploy_run 'Checking PostgreSQL server' 60 "$work/deploy-postgres.json" az postgres flexible-server show \
    --name "${env_values[POSTGRES_SERVER_NAME]}" --resource-group "$group" --subscription "$subscription" \
    --query '{id:id,state:state,version:version,publicAccess:network.publicNetworkAccess,fqdn:fullyQualifiedDomainName}' \
    --output json --only-show-errors || { deploy_block 'Cannot read the selected PostgreSQL server.'; return 1; }
  value=$(jq -r '.id // empty' "$work/deploy-postgres.json")
  [[ "${value,,}" == *"/resourcegroups/${group,,}/providers/microsoft.dbforpostgresql/flexibleservers/${env_values[POSTGRES_SERVER_NAME],,}" ]] ||
    deploy_block 'The saved PostgreSQL name does not resolve inside the selected resource group.'
  jq -e '.state == "Ready" and .publicAccess == "Disabled"' "$work/deploy-postgres.json" >/dev/null ||
    deploy_block 'PostgreSQL must be Ready and private before workload deployment.'
  jq -e --arg fqdn "${env_values[POSTGRES_FQDN]}" '.fqdn == $fqdn' \
    "$work/deploy-postgres.json" >/dev/null ||
    deploy_block 'The saved PostgreSQL FQDN does not match the selected server.'

  deploy_run 'Checking PostgreSQL extension allowlist' 60 "$work/deploy-extensions.json" az postgres flexible-server parameter show \
    --name azure.extensions --server-name "${env_values[POSTGRES_SERVER_NAME]}" \
    --resource-group "$group" --subscription "$subscription" --output json --only-show-errors ||
    { deploy_block 'Cannot verify PostgreSQL extensions; allowlist vector and uuid-ossp before deployment.'; return 1; }
  value=$(jq -r '.value // empty' "$work/deploy-extensions.json")
  local extensions=${value,,}
  extensions=${extensions//[[:space:]]/}
  [[ ",$extensions," == *',vector,'* && ",$extensions," == *',uuid-ossp,'* ]] ||
    deploy_block 'PostgreSQL azure.extensions must allow both vector and uuid-ossp.'

  deploy_run 'Checking container registry' 60 "$work/deploy-acr.json" az acr show \
    --name "${env_values[ACR_NAME]}" --resource-group "$group" --subscription "$subscription" \
    --query '{id:id,loginServer:loginServer,adminUserEnabled:adminUserEnabled}' \
    --output json --only-show-errors || { deploy_block 'Cannot read the selected ACR.'; return 1; }
  value=$(jq -r '.id // empty' "$work/deploy-acr.json")
  [[ "${value,,}" == *"/resourcegroups/${group,,}/providers/microsoft.containerregistry/registries/${env_values[ACR_NAME],,}" ]] ||
    deploy_block 'The saved ACR name does not resolve inside the selected resource group.'
  jq -e '.adminUserEnabled == false' "$work/deploy-acr.json" >/dev/null ||
    deploy_block 'ACR admin credentials must remain disabled.'
  value=$(jq -r '.loginServer // empty' "$work/deploy-acr.json")
  [[ "${value,,}" == "${env_values[ACR_LOGIN_SERVER],,}" ]] ||
    deploy_block 'The saved ACR login server does not match the selected registry.'

  deploy_run 'Checking Blob Storage account' 60 "$work/deploy-storage.json" az storage account show \
    --name "${env_values[STORAGE_ACCOUNT_NAME]}" --resource-group "$group" --subscription "$subscription" \
    --query '{id:id,allowSharedKeyAccess:allowSharedKeyAccess,blobEndpoint:primaryEndpoints.blob}' \
    --output json --only-show-errors || { deploy_block 'Cannot read the selected Blob Storage account.'; return 1; }
  value=$(jq -r '.id // empty' "$work/deploy-storage.json")
  [[ "${value,,}" == *"/resourcegroups/${group,,}/providers/microsoft.storage/storageaccounts/${env_values[STORAGE_ACCOUNT_NAME],,}" ]] ||
    deploy_block 'The saved Storage account does not resolve inside the selected resource group.'
  jq -e '.allowSharedKeyAccess == false and (.blobEndpoint | type == "string" and startswith("https://"))' \
    "$work/deploy-storage.json" >/dev/null ||
    deploy_block 'Blob Storage must use HTTPS and managed identity, with shared-key access disabled.'
  if ! deploy_run 'Checking the document container' 60 "$work/deploy-container.json" \
    az storage container-rm show --name "${env_values[DOCUMENT_CONTAINER_NAME]}" \
    --storage-account "${env_values[STORAGE_ACCOUNT_NAME]}" --resource-group "$group" \
    --subscription "$subscription" --query '{name:name,publicAccess:publicAccess}' --output json --only-show-errors ||
    ! jq -e --arg name "${env_values[DOCUMENT_CONTAINER_NAME]}" \
      '.name == $name and (.publicAccess == null or .publicAccess == "None")' "$work/deploy-container.json" >/dev/null; then
    deploy_block 'The saved document container must exist and disallow anonymous access.'
  fi

  deploy_run 'Checking Foundry account' 60 "$work/deploy-ai.json" az cognitiveservices account show \
    --name "${env_values[AI_ACCOUNT_NAME]}" --resource-group "$group" --subscription "$subscription" \
    --query '{id:id,endpoint:properties.endpoints."OpenAI Language Model Instance API",publicAccess:properties.publicNetworkAccess}' \
    --output json --only-show-errors || { deploy_block 'Cannot read the selected Foundry account.'; return 1; }
  value=$(jq -r '.id // empty' "$work/deploy-ai.json")
  [[ "${value,,}" == *"/resourcegroups/${group,,}/providers/microsoft.cognitiveservices/accounts/${env_values[AI_ACCOUNT_NAME],,}" ]] ||
    deploy_block 'The saved Foundry account does not resolve inside the selected resource group.'
  jq -e --arg endpoint "${env_values[AI_ACCOUNT_ENDPOINT]}" \
    '.endpoint == $endpoint and .publicAccess == "Disabled"' "$work/deploy-ai.json" >/dev/null ||
    deploy_block 'Foundry endpoint must match the saved value and public access must remain disabled.'
  deploy_run 'Checking Foundry model deployments' 60 "$work/deploy-models.json" az cognitiveservices account deployment list \
    --name "${env_values[AI_ACCOUNT_NAME]}" --resource-group "$group" --subscription "$subscription" \
    --query '[].{name:name,state:properties.provisioningState}' --output json --only-show-errors ||
    { deploy_block 'Cannot read the selected Foundry model deployments.'; return 1; }
  for value in "${env_values[AI_EMBEDDING_DEPLOYMENT_NAME]}" "${env_values[AI_INFERENCE_DEPLOYMENT_NAME]}"; do
    jq -e --arg name "$value" 'any(.[]; .name == $name and .state == "Succeeded")' \
      "$work/deploy-models.json" >/dev/null ||
      deploy_block 'A configured Foundry model deployment is missing or not successful.'
  done

  deploy_read_vault_metadata || return 1
  local -a required_secrets=(ai-provider-api-key postgres-admin-password)
  for value in "${required_secrets[@]}"; do
    jq -e --arg name "${value,,}" 'any(.[]; (.name | ascii_downcase) == $name and .enabled == true)' \
      "$work/deploy-secrets.json" >/dev/null ||
      deploy_block 'Key Vault is missing enabled secret metadata for a required deployment credential.'
  done
  if [[ -n "$app_admin_secret" ]]; then
    state=$(deploy_admin_state "$app_admin_secret") ||
      { deploy_block 'App admin secret metadata is invalid or disabled.'; return 1; }
    if [[ -n "${env_values[ETHELAPP_ADMIN_PASSWORD]-}" && "$state" == missing ]]; then
      deploy_block 'The saved App admin reference points to a missing secret; restore it before deploying.'
    fi
    if [[ "$state" == enabled && -n "${admin_password_file:-}" && "${check_deploy:-false}" != true &&
      "${reset_admin:-false}" != true ]]; then
      deploy_block 'App admin password already exists; use --reset-admin-password to change it.'
    fi
  fi

  deploy_run 'Creating a private temporary AKS context' 90 "$work/get-credentials.json" az aks get-credentials \
    --name "${env_values[AKS_CLUSTER_NAME]}" --resource-group "$group" --subscription "$subscription" \
    --file "$work/kubeconfig" --format exec --overwrite-existing --only-show-errors ||
    { deploy_block 'Cannot create an Entra-authenticated temporary AKS context.'; return 1; }
  deploy_run 'Configuring temporary AKS authentication' 60 "$work/kubelogin.out" \
    kubelogin convert-kubeconfig --login azurecli --kubeconfig "$work/kubeconfig" ||
    { deploy_block 'Cannot configure Entra authentication for the temporary AKS context.'; return 1; }
  local -a kube=(kubectl --kubeconfig "$work/kubeconfig" --request-timeout=30s)
  deploy_run 'Checking Kubernetes API access' 45 "$work/deploy-nodes.json" \
    "${kube[@]}" get nodes -o json ||
    { deploy_block 'The deployment identity cannot read the selected AKS cluster.'; return 1; }
  jq -e '.items | length > 0 and all(.[]; any(.status.conditions[]; .type == "Ready" and .status == "True"))' \
    "$work/deploy-nodes.json" >/dev/null ||
    deploy_block 'AKS has no Ready nodes.'
  if ! deploy_run 'Checking managed Gateway API class' 30 "$work/deploy-gatewayclass.json" \
    "${kube[@]}" get gatewayclass approuting-istio -o json; then
    deploy_block 'Managed GatewayClass approuting-istio is missing; enable and verify AKS Gateway API prerequisites.'
  elif ! jq -e '.status.conditions | any(.type == "Accepted" and .status == "True")' \
    "$work/deploy-gatewayclass.json" >/dev/null; then
    deploy_block 'Managed GatewayClass approuting-istio is not Accepted.'
  fi
  for value in gateways.gateway.networking.k8s.io httproutes.gateway.networking.k8s.io \
    defaultdomaincertificates.approuting.kubernetes.azure.com; do
    if ! deploy_run 'Checking managed HTTPS CRDs' 30 "$work/deploy-crd.json" \
      "${kube[@]}" get crd "$value" -o json; then
      deploy_block "Managed HTTPS CRD $value is unavailable."
    elif ! jq -e 'any(.status.conditions[]?; .type == "Established" and .status == "True")' \
      "$work/deploy-crd.json" >/dev/null; then
      deploy_block "Managed HTTPS CRD $value is not Established."
    fi
  done
  deploy_check_managed_domain || return 1

  [[ ${#deploy_blockers[@]} == 0 ]]
}

command_deploy() {
  local environment
  require az
  require azd
  [[ -z "$SETTINGS_ERROR" ]] || die 1 "$SETTINGS_ERROR"
  environment=${env_values[AZURE_ENV_NAME]-}
  [[ -n "$environment" ]] || die 2 'Select a saved azd environment before deploying workloads.'
  if [[ "$check_deploy" == true ]]; then
    [[ "$yes" != true ]] || die 2 'Use --check without --yes; no confirmation is needed for read-only preflight.'
  elif [[ "$reset_admin" != true ]]; then
    [[ "$app_ref_set" == false && "$flow_ref_set" == false ]] ||
      die 2 'Use --check to verify alternate refs; rollout uses the reviewed pins only.'
    require tar
    require envsubst
    require curl
  fi
  [[ -z "$admin_password_file" ]] || deploy_validate_admin_file
  require git
  require kubectl
  require kubelogin

  printf 'Workload preflight for saved azd environment %s.\n' "$environment"
  if ! deploy_check_target; then
    printf '%s\n' 'Workload preflight is blocked:' >&2
    printf '  - %s\n' "${deploy_blockers[@]}" >&2
    return 1
  fi
  if [[ "$reset_admin" == true ]]; then
    printf '%s\n' 'PASS - selected Azure target and public HTTPS prerequisites.'
    deploy_reset_admin
    return
  fi
  # Resolve source refs only after the Azure target passes preflight.
  # shellcheck source=scripts/commands/refs.sh
  source "$root/scripts/commands/refs.sh"
  source_manifest_validate
  jq -e 'map(.name) == ["ethelapp", "ethelflow"]' "$root/config/sources.json" >/dev/null ||
    die 1 'The deployment source manifest must list EthelApp followed by EthelFlow.'
  source_resolve 0 || die 1 "EthelApp source check failed: $SOURCE_ERROR"
  local app_commit=$SOURCE_COMMIT
  source_resolve 1 || die 1 "EthelFlow source check failed: $SOURCE_ERROR"
  local flow_commit=$SOURCE_COMMIT
  printf 'PASS - selected Azure target and public HTTPS prerequisites.\n'
  printf 'PASS - source pins %s (App), %s (Flow).\n' "$app_commit" "$flow_commit"
  if [[ "$check_deploy" == true ]]; then
    if [[ -z "${env_values[ETHELAPP_ADMIN_PASSWORD]-}" ]]; then
      printf '%s\n' 'Read-only preflight completed; the App admin reference will be saved during rollout.'
    else
      printf '%s\n' 'Read-only preflight completed; no Azure or Kubernetes resources were changed.'
    fi
    return 0
  fi
  local prompt="Deploy to ${env_values[AKS_CLUSTER_NAME]} in ${env_values[AZURE_RESOURCE_GROUP]} ($environment)? This bills ACR builds, model checks and the ${platform_settings[APP_NODE_VM_SKU]} app node, writes database/Key Vault state, and exposes App over public HTTPS."
  if [[ "$yes" != true ]]; then
    [[ -n "${AZETHEL_TUI_SOCKET:-}" || -t 0 ]] || die 2 "$prompt Run interactively or use --yes to confirm."
    [[ -n "${AZETHEL_TUI_SOCKET:-}" ]] || require gum
    ui_prompt confirm "$prompt" || exit 130
  else
    printf '%s\n' "$prompt"
  fi
  deploy_release "$app_commit" "$flow_commit"
}
