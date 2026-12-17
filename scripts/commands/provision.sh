#!/usr/bin/env bash
# shellcheck disable=SC2154

provision_timeline_event() {
  local action=$1 id=$2 label=${3:-}
  [[ "${command_name:-}" == provision ]] || return 0
  if [[ -n "${AZETHEL_TUI_SOCKET:-}" ]]; then
    printf 'AZETHEL_TIMELINE\t%s\t%s\t%s\n' "$action" "$id" "$label"
  elif [[ "$action" == fail ]]; then
    if [[ "$rich" == true && -z "${NO_COLOR:-}" ]]; then
      gum style --bold --foreground 203 "│  ✕  $label (interrupted or failed)"
    else
      printf '|  ! %s (interrupted or failed)\n' "$label"
    fi
  fi
}

provision_timeline_init() {
  [[ "$command_name" == provision && -n "${AZETHEL_TUI_SOCKET:-}" ]] || return 0
  local record label
  while IFS='|' read -r record label; do
    provision_timeline_event plan "$record" "$label"
  done <<'STEPS'
target|Check Azure target and settings
keyvault|Check Key Vault access
validate|Validate infrastructure
providers|Register required Azure resource providers
features|Enable AKS managed HTTPS
settings|Save deployment settings
dependencies|Deploy shared services (Key Vault)
secret|Prepare PostgreSQL secret
deploy|Provision infrastructure
extensions|Enable PostgreSQL extensions
ai-key|Sync Foundry API key to Key Vault
verify|Verify deployed resources
STEPS
}

provision_timeline_start() {
  [[ "$command_name" == provision ]] || return 0
  timeline_id=$1 timeline_label=$2
  provision_timeline_event start "$timeline_id" "$timeline_label"
}

provision_timeline_done() {
  [[ "$command_name" == provision ]] || return 0
  provision_timeline_event done "$timeline_id" "$timeline_label"
  timeline_id='' timeline_label=''
}

provision_timeline_skip() {
  provision_timeline_event skip "$1" "$2"
}

provision_timeline_exit() {
  local status=$1
  if [[ "$status" != 0 && -n "${timeline_id:-}" ]]; then
    provision_timeline_event fail "$timeline_id" "$timeline_label"
  fi
}

provision_wait_active_deployments() {
  local deadline=$1 group='' remaining names
  if declare -p env_values >/dev/null 2>&1; then
    group=${env_values[AZURE_RESOURCE_GROUP]:-}
  fi
  [[ -n "$group" && -n "${subscription:-}" ]] || return 0
  while true; do
    remaining=$((deadline - SECONDS))
    (( remaining > 0 )) || return 1
    if ! RUN_TITLE='Checking for in-flight Azure deployments' run_capture "$work/active-deployments.json" \
      "$(( remaining < 60 ? remaining : 60 ))" az deployment group list \
      --resource-group "$group" --subscription "$subscription" \
      --query "[?properties.provisioningState=='Running' || properties.provisioningState=='Accepted'].name" \
      --output json --only-show-errors; then
      return 0
    fi
    names=$(jq -r 'if type == "array" and length > 0 then join(", ") else "" end' "$work/active-deployments.json" 2>/dev/null || true)
    [[ -n "$names" ]] || return 0
    remaining=$((deadline - SECONDS))
    (( remaining > 15 )) || return 1
    printf 'Waiting for in-flight Azure deployment(s) (%s) to finish...\n' "$names" >&2
    if [[ -n "${AZETHEL_TUI_SOCKET:-}" ]]; then
      provision_timeline_event detail "${timeline_id:-}" "Waiting for in-flight Azure deployment(s): $names"
    fi
    RUN_TITLE='Waiting for in-flight Azure deployments' run_capture "$work/active-wait.out" 20 sleep 15 ||
      die 1 "Could not wait for in-flight Azure deployments: $RUN_ERROR"
  done
}

provision_run() {
  local seconds=$1 title=$2 stream status attempt=1 delay=30 started=$SECONDS remaining
  shift 2
  if [[ "$command_name" == provision && -n "${AZETHEL_TUI_SOCKET:-}" ]]; then
    provision_timeline_event detail "${timeline_id:-}" "$title"
  elif [[ "$verbose" == true ]]; then
    printf '%s\n' "$title"
  fi
  while true; do
    if [[ "$1" == azd && "${2:-}" == provision ]]; then
      if ! provision_wait_active_deployments $((started + seconds)); then
        RUN_ERROR="In-flight Azure deployments did not finish within ${seconds}s."
        break
      fi
    fi
    remaining=$((seconds - SECONDS + started))
    if (( remaining <= 0 )); then
      RUN_ERROR="$1 exceeded its ${seconds}s total time limit."
      break
    fi
    if RUN_TITLE="$title" run_capture "$work/provision.out" "$remaining" "$@"; then
      return 0
    else
      status=$?
    fi
    if [[ "$1" == azd && "${2:-}" == provision && "$status" != 124 && "$status" != 137 &&
      "$status" != 126 && "$status" != 127 && "$status" != 130 && "$status" != 143 ]] &&
      (( attempt < 4 && seconds - SECONDS + started > delay )) &&
      ! grep -Eiq 'AuthorizationFailed|Forbidden|BadRequest|InvalidTemplate|InvalidParameter|MissingRequiredParameter|QuotaExceeded|InsufficientQuota|RequestDisallowedByPolicy' "$work/provision.out" "$work/command.err" &&
      grep -Eiq 'RequestConflict|DeploymentActive|AnotherOperationInProgress|AccountOperationInProgress|AccountProvisioningStateNotSucceeded|another operation.*(in progress|ongoing)|provisioning state.*(Accepted|Creating|Updating)|TooManyRequests|HTTP.?429|ServiceUnavailable|BadGateway|GatewayTimeout|InternalServerError|connection reset|unexpected EOF|(^|[^[:alnum:]])EOF([^[:alnum:]]|$)|TLS handshake timeout|i/o timeout|temporary failure in name resolution|context deadline exceeded|dial tcp' "$work/provision.out" "$work/command.err"; then
      printf 'Azure operation still in progress or transiently interrupted; retrying provisioning in %ss (attempt %s/4).\n' "$delay" "$((attempt + 1))" >&2
      if [[ -n "${AZETHEL_TUI_SOCKET:-}" ]]; then
        provision_timeline_event detail "${timeline_id:-}" "Waiting ${delay}s before provisioning retry $((attempt + 1))/4"
      fi
      mv "$work/command.err" "$work/provision-retry.err"
      RUN_TITLE="Waiting for Azure operations to settle" run_capture "$work/provision-retry.out" "$((delay + 5))" sleep "$delay" ||
        die 1 "Could not wait for the provisioning retry: $RUN_ERROR"
      mv "$work/provision-retry.err" "$work/command.err"
      attempt=$((attempt + 1))
      delay=$((delay * 2))
      continue
    fi
    break
  done
  # Do not replay other calls: their output can contain credentials.
  if [[ "$1" == azd && "${2:-}" == provision && ( -s "$work/provision.out" || -s "$work/command.err" ) ]]; then
    printf 'azd provision diagnostics (stdout, then stderr):\n' >&2
    for stream in "$work/provision.out" "$work/command.err"; do
      [[ -s "$stream" ]] || continue
      cat -- "$stream" >&2
      printf '\n' >&2
    done
    RUN_ERROR=${RUN_ERROR/; run it directly for details./.}
  fi
  die 1 "$title failed: $RUN_ERROR No further lifecycle steps were attempted; inspect the native tool and retry ./azethel $command_name."
}

provision_set() {
  provision_run 30 "Saving $1 in the selected azd environment" azd env set "$1" "$2"
}

provision_group_exists() {
  provision_run 60 "Checking resource group $1" az group exists \
    --name "$1" --subscription "$subscription" --output json --only-show-errors
  group_missing=$(jq -ers 'if . == [true] then "false" elif . == [false] then "true" else empty end' "$work/provision.out") ||
    die 1 "Azure did not confirm whether $1 exists. No resources or settings were changed."
}

provision_select_group() {
  local pending=${env_values[AZETHEL_PENDING_RESOURCE_GROUP]:-}
  [[ "${settings[PROJECT_PREFIX]}" =~ ^[a-z][a-z0-9-]{0,77}$ ]] ||
    die 2 "The project prefix must start with a lowercase letter and contain only lowercase letters, digits and hyphens (at most 78 characters)."
  group=${env_values[AZURE_RESOURCE_GROUP]:-}
  [[ -z "$pending" || "$pending" == "$group" ]] ||
    die 2 "A pending resource group $pending differs from the selected target. Restore that target before retrying; no group was abandoned."
  if [[ -n "$group" ]]; then
    provision_group_exists "$group"
    [[ "$group_missing" == true ]] || return 0
    [[ -z "$pending" ]] || return 0
  fi
  require openssl
  local suffix
  suffix=$(openssl rand -hex 4) || die 1 "Could not generate a resource group name. No resources or settings were changed."
  [[ "$suffix" =~ ^[a-f0-9]{8}$ ]] || die 1 "Invalid resource group naming token. No resources or settings were changed."
  group="rg-${settings[PROJECT_PREFIX]}-$suffix"
  provision_group_exists "$group"
  [[ "$group_missing" == true ]] ||
    die 2 "Generated resource group $group already exists. Retry to choose a new name; no existing group was adopted."
  env_values[AZURE_RESOURCE_GROUP]=$group
}

provision_clear_outputs() {
  local key
  for key in AKS_CLUSTER_NAME AKS_CLUSTER_ID ACR_NAME ACR_LOGIN_SERVER KEY_VAULT_NAME KEY_VAULT_ID \
    STORAGE_ACCOUNT_NAME DOCUMENT_CONTAINER_NAME POSTGRES_SERVER_NAME POSTGRES_FQDN \
    RUNTIME_IDENTITY_CLIENT_ID BOOTSTRAP_IDENTITY_CLIENT_ID POSTGRES_ADMIN_PASSWORD \
    PROVISION_BOOTSTRAP_ONLY PROVISION_POSTGRES \
    AI_ACCOUNT_ID AI_ACCOUNT_NAME AI_ACCOUNT_ENDPOINT AI_PROJECT_ID AI_PROJECT_NAME \
    AI_EMBEDDING_DEPLOYMENT_NAME AI_INFERENCE_DEPLOYMENT_NAME AI_PRIVATE_ENDPOINT_ID; do
    provision_set "$key" ""
    env_values[$key]=''
    unset "$key"
  done
}

provision_vault_failure_kind() {
  if grep -Eiq 'ForbiddenByFirewall|ForbiddenByConnection|network.*(denied|blocked)|client address.*not authorized|public network access|private endpoint' "$work/command.err"; then
    printf '%s' network
  elif grep -Eiq 'ForbiddenByRbac|AuthorizationFailed|not authorized to perform action|does not have.*permission|AccessDenied' "$work/command.err"; then
    printf '%s' authorization
  elif grep -Eiq 'VaultNotFound|ResourceNotFound|could not be found|was not found' "$work/command.err"; then
    printf '%s' missing
  elif grep -Eiq 'Unauthorized|HTTP.?401|authentication failed|token expired' "$work/command.err"; then
    printf '%s' authentication
  else
    printf '%s' unknown
  fi
}

provision_load_vault_details() {
  local vault=$1
  local RUN_TITLE='Checking Key Vault configuration'
  run_capture "$work/provision-vault.json" 60 az keyvault show --subscription "$subscription" \
    --name "$vault" --query '{id:id,rbac:properties.enableRbacAuthorization}' --output json --only-show-errors || return 1
  jq -e 'type == "object" and (.id | type == "string" and length > 0) and (.rbac | type == "boolean")' \
    "$work/provision-vault.json" >/dev/null
}

provision_confirm_vault_access_repair() {
  local vault=$1 mode=$2
  local prompt="Grant provisioning identity $deployer_id secret access on Key Vault $vault ($mode)?"
  if [[ "$yes" == true ]]; then return 0; fi
  [[ -n "${AZETHEL_TUI_SOCKET:-}" || ( "$rich" == true && -t 0 ) ]] ||
    die 2 "$prompt Run interactively or rerun with --yes to confirm."
  ui_prompt confirm "$prompt" || exit 130
}

provision_try_fix_vault_access() {
  local vault=$1 failure_kind=$2 subject=${3:-'PostgreSQL password'} mode role_scope expected_scope delay
  local RUN_TITLE='Repairing Key Vault secret access'
  [[ "$command_name" == provision && "$fix_key_vault_access" != false && "$failure_kind" == authorization ]] || return 1
  provision_load_vault_details "$vault" ||
    die 1 "Key Vault denied secret access, and its authorization mode could not be inspected. Verify the vault name, subscription, and control-plane read access; no $subject was generated or replaced."
  [[ -n "$provisioning_principal_type" ]] ||
    die 1 "Cannot determine whether the provisioning identity is a user or service principal; refusing to change Key Vault permissions. No permissions or secret values were changed."
  role_scope=$(jq -r '.id' "$work/provision-vault.json")
  expected_scope="/subscriptions/$subscription/resourceGroups/${env_values[AZURE_RESOURCE_GROUP]}/providers/Microsoft.KeyVault/vaults/$vault"
  [[ "${role_scope,,}" == "${expected_scope,,}" ]] ||
    die 1 "Key Vault $vault is not in the selected resource group ${env_values[AZURE_RESOURCE_GROUP]}; refusing to repair permissions. Check the saved Key Vault and deployment target. No permissions or secret values were changed."
  if jq -e '.rbac == true' "$work/provision-vault.json" >/dev/null; then
    mode='Azure RBAC; grants Key Vault Secrets Officer at this vault only'
    provision_confirm_vault_access_repair "$vault" "$mode"
    if ! run_capture "$work/provision-role-assignment.json" 90 az role assignment create \
      --assignee-object-id "$deployer_id" --assignee-principal-type "$provisioning_principal_type" \
      --role 'Key Vault Secrets Officer' --scope "$role_scope" \
      --subscription "$subscription" --output json --only-show-errors; then
      die 1 "Could not assign Key Vault Secrets Officer to provisioning identity $deployer_id. Have an administrator with role-assignment write permission grant that role to this identity at $role_scope; no $subject was generated or replaced."
    fi
  else
    [[ "$fix_key_vault_access" == true ]] || return 1
    mode='Key Vault access policy; grants secret get, list, and set at this vault only'
    provision_confirm_vault_access_repair "$vault" "$mode"
    if ! run_capture "$work/provision-access-policy.json" 90 az keyvault set-policy --subscription "$subscription" \
      --name "$vault" --object-id "$deployer_id" --secret-permissions get list set --output none --only-show-errors; then
      die 1 "Could not update the Key Vault access policy for provisioning identity $deployer_id. Have an administrator grant secret get, list, and set access on this vault; no $subject was generated or replaced."
    fi
  fi
  for delay in 0 5 10 20 40 60; do
    if (( delay > 0 )); then
      if (( delay == 5 )); then
        printf 'Waiting for Key Vault permissions to propagate...\n' >&2
      fi
      RUN_TITLE='Waiting for Key Vault permissions to propagate' \
        run_capture "$work/provision-vault-wait.out" "$((delay + 5))" sleep "$delay" ||
        die 1 "The vault permission repair was applied, but the propagation wait failed: $RUN_ERROR"
    fi
    if RUN_TITLE='Verifying Key Vault secret access' run_capture "$work/provision-secrets.json" 60 az keyvault secret list \
      --subscription "$subscription" --vault-name "$vault" --output json --only-show-errors; then
      printf 'Key Vault access repaired for provisioning identity %s (%s).\n' "$deployer_id" "$mode"
      return 0
    fi
    case "$(provision_vault_failure_kind)" in
      authorization) ;;
      network)
        die 1 "The vault permission repair was applied, but Key Vault network access still blocks this machine. Check the vault firewall/private endpoint and rerun from an allowed network; no $subject was generated or replaced."
        ;;
      *)
        die 1 "The vault permission repair was applied, but secret access could not be verified: $RUN_ERROR No $subject was generated or replaced."
        ;;
    esac
  done
  die 1 "The vault permission repair was applied, but secret listing is still denied. Retry ./azethel provision in the same environment after propagation. If access remains denied, have an administrator check for deny assignments or other restrictions; no $subject was generated or replaced."
}

provision_vault_access_failure() {
  local vault=$1 failure_kind=$2 subject=${3:-'PostgreSQL password'} guidance
  case "$failure_kind" in
    network)
      die 1 "Key Vault $vault rejected this machine's network path. Check the vault firewall, public-network setting, private endpoint, and DNS; retry from an allowed network. RBAC changes will not fix a network denial. No $subject was generated or replaced."
      ;;
    authorization)
      if provision_load_vault_details "$vault"; then
        if jq -e '.rbac == true' "$work/provision-vault.json" >/dev/null; then
          guidance="Omit --fix-key-vault-access=false to allow the vault-scoped repair, or have an administrator run: az role assignment create --assignee-object-id $deployer_id --assignee-principal-type $provisioning_principal_type --role 'Key Vault Secrets Officer' --scope \"\$(az keyvault show --name $vault --subscription $subscription --query id -o tsv)\"."
        else
          guidance="For this access-policy vault, opt in with --fix-key-vault-access and confirm, or have an administrator grant secret get, list, and set access on this vault."
        fi
      else
        guidance="Have an administrator verify this identity has secret list/get/set access on the vault and can read the vault's authorization settings."
      fi
      die 1 "Key Vault $vault denied secret-metadata access for provisioning identity $deployer_id. $guidance No $subject was generated or replaced."
      ;;
    missing)
      die 1 "Key Vault $vault was not found in the selected subscription. Verify the selected target; to start fresh, review and finish this lifetime with ./azethel deprovision, then use ./azethel provision --create-resource-group. No $subject was generated or replaced."
      ;;
    authentication)
      die 1 "Azure authentication was rejected while checking Key Vault $vault. Sign in again with az and azd using the same provisioning identity, then retry; no $subject was generated or replaced."
      ;;
    *)
      die 1 "Could not list secret metadata from Key Vault $vault. Check the vault name and subscription, then run 'az keyvault secret list --subscription $subscription --vault-name $vault --output table' for the Azure error. If it reports ForbiddenByRbac, grant secret access; if it reports ForbiddenByFirewall, fix vault networking. No $subject was generated or replaced."
      ;;
  esac
}

provision_read_vault_secret_metadata() {
  local vault=$1 subject=${2:-'PostgreSQL password'} failure_kind secret
  if (( $# >= 2 )); then shift 2; else shift; fi
  local -a required_secrets=("$@")
  (( ${#required_secrets[@]} > 0 )) || required_secrets=(postgres-admin-password)
  local RUN_TITLE='Checking Key Vault secret access'
  [[ "$vault" =~ ^[a-zA-Z][a-zA-Z0-9-]{1,22}[a-zA-Z0-9]$ ]] ||
    die 1 "The selected environment has no valid KEY_VAULT_NAME; no password was generated or replaced."
  if ! run_capture "$work/provision-secrets.json" 60 az keyvault secret list \
    --subscription "$subscription" --vault-name "$vault" --output json --only-show-errors; then
    failure_kind=$(provision_vault_failure_kind)
    if ! provision_try_fix_vault_access "$vault" "$failure_kind" "$subject"; then
      provision_vault_access_failure "$vault" "$failure_kind" "$subject"
    fi
  fi
  jq -e 'type == "array" and all(.[]; (.name | type == "string") and (.attributes.enabled | type == "boolean"))' \
    "$work/provision-secrets.json" >/dev/null || die 1 "Invalid Key Vault secret metadata; no $subject was generated or replaced."
  for secret in "${required_secrets[@]}"; do
    if jq -e --arg secret "$secret" 'any(.[]; .name == $secret)' "$work/provision-secrets.json" >/dev/null; then
      jq -e --arg secret "$secret" \
        '[.[] | select(.name == $secret)] | length == 1 and .[0].attributes.enabled == true' \
        "$work/provision-secrets.json" >/dev/null ||
        die 1 "The existing Key Vault secret $secret is disabled or ambiguous; inspect Key Vault before retrying. It was not replaced."
    fi
  done
}

provision_read_env_outputs() {
  local line key raw decoded
  provision_run 20 "Reading selected azd settings" azd --cwd "$root" env get-values \
    --environment "${env_values[AZURE_ENV_NAME]}" --no-prompt
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" == *=* ]] || continue
    key=${line%%=*}
    raw=${line#*=}
    raw=${raw%$'\r'}
    if [[ "$raw" == \"* ]]; then
      decoded=$(printf '%s\n' "$raw" | jq -er 'if type == "string" then . else error("expected string") end' 2>/dev/null) ||
        die 1 "The selected azd environment contains an invalid quoted value."
    elif [[ "$raw" == \'*\' ]]; then decoded=${raw:1:${#raw}-2}
    else decoded=$raw; fi
    saved_outputs[$key]=$decoded
  done <"$work/provision.out"
}

provision_sync_outputs() {
  local scope=${1:-full} module spec env_key out_key value need_module
  local -A saved_outputs=()
  local -a modules=(shared) specs=() assignments=()
  if [[ "$scope" != shared-only ]]; then
    modules+=(identities aks foundry)
    [[ "$skip_postgres" == true ]] || modules+=(postgres)
  fi
  provision_read_env_outputs
  for module in "${modules[@]}"; do
    case "$module" in
      shared)
        specs=(
          ACR_NAME:registryName ACR_LOGIN_SERVER:registryLoginServer
          KEY_VAULT_NAME:vaultName KEY_VAULT_ID:vaultId
          STORAGE_ACCOUNT_NAME:storageName DOCUMENT_CONTAINER_NAME:documentContainerName
        ) ;;
      identities)
        specs=(
          RUNTIME_IDENTITY_CLIENT_ID:runtimeIdentityClientId
          BOOTSTRAP_IDENTITY_CLIENT_ID:bootstrapIdentityClientId
        ) ;;
      aks)
        specs=(AKS_CLUSTER_NAME:clusterName AKS_CLUSTER_ID:clusterId) ;;
      foundry)
        specs=(
          AI_ACCOUNT_ID:foundryAccountId AI_ACCOUNT_NAME:foundryAccountName
          AI_ACCOUNT_ENDPOINT:foundryAccountEndpoint AI_PROJECT_ID:foundryProjectId
          AI_PROJECT_NAME:foundryProjectName AI_EMBEDDING_DEPLOYMENT_NAME:embeddingDeploymentName
          AI_INFERENCE_DEPLOYMENT_NAME:inferenceDeploymentName AI_PRIVATE_ENDPOINT_ID:privateEndpointId
        ) ;;
      postgres)
        specs=(POSTGRES_SERVER_NAME:serverName POSTGRES_FQDN:fqdn) ;;
    esac
    need_module=false
    for spec in "${specs[@]}"; do
      env_key=${spec%%:*}
      if [[ -z "${saved_outputs[$env_key]:-}" ]]; then
        need_module=true
        break
      fi
      env_values[$env_key]=${saved_outputs[$env_key]}
    done
    [[ "$need_module" == true ]] || continue
    provision_run 60 "Checking the completed $module deployment" \
      az deployment group show --name "$module" --subscription "${env_values[AZURE_SUBSCRIPTION_ID]}" \
      --resource-group "${env_values[AZURE_RESOURCE_GROUP]}" --output json --only-show-errors
    jq -e '.properties.provisioningState == "Succeeded" and
      (.properties.outputs | type == "object")' "$work/provision.out" >/dev/null ||
      die 1 "The $module deployment has not succeeded; inspect its Azure deployment operations."
    cp "$work/provision.out" "$work/sync-module.json"
    for spec in "${specs[@]}"; do
      env_key=${spec%%:*}
      out_key=${spec#*:}
      if [[ -n "${saved_outputs[$env_key]:-}" ]]; then
        env_values[$env_key]=${saved_outputs[$env_key]}
        continue
      fi
      value=$(jq -er --arg key "$out_key" '.properties.outputs[$key].value | strings | select(length > 0)' "$work/sync-module.json") ||
        die 1 "The $module deployment is missing the expected $out_key output."
      assignments+=("$env_key=$value")
      env_values[$env_key]=$value
      saved_outputs[$env_key]=$value
    done
  done
  if (( ${#assignments[@]} > 0 )); then
    provision_run 30 "Syncing deployment outputs into the selected azd environment" \
      azd --cwd "$root" env set "${assignments[@]}" --environment "${env_values[AZURE_ENV_NAME]}" --no-prompt
  fi
}

provision_sync_ai_provider_key() {
  local vault=$1 account_name failure_kind attempt=1 delay=10
  if [[ -z "$vault" ]]; then
    vault=${env_values[KEY_VAULT_NAME]:-}
  fi
  if [[ -z "$vault" ]]; then
    local RUN_TITLE='Reading the provisioned Key Vault name'
    run_capture "$work/ai-vault-name" 30 azd env get-value KEY_VAULT_NAME ||
      die 1 "Cannot read KEY_VAULT_NAME from the selected azd environment; the Foundry account key was not retrieved."
    vault=$(<"$work/ai-vault-name")
  fi
  account_name=${env_values[AI_ACCOUNT_NAME]:-}
  if [[ -z "$account_name" ]]; then
    local RUN_TITLE='Reading the provisioned Foundry account name'
    run_capture "$work/ai-account-name" 30 azd env get-value AI_ACCOUNT_NAME ||
      die 1 "Cannot read AI_ACCOUNT_NAME from the selected azd environment; the Foundry account key was not retrieved."
    account_name=$(<"$work/ai-account-name")
  fi
  [[ "$account_name" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]{1,62}[a-zA-Z0-9]$ ]] ||
    die 1 "The selected environment has no valid AI_ACCOUNT_NAME; the Foundry account key was not retrieved."
  [[ -n "$vault" ]] ||
    die 1 "The selected environment has no KEY_VAULT_NAME; the Foundry account key was not retrieved."
  if [[ "${secret_metadata_checked:-false}" != true ]]; then
    provision_read_vault_secret_metadata "$vault" 'AI provider key' ai-provider-api-key
    secret_metadata_checked=true
  fi

  local RUN_TITLE='Retrieving the Foundry API key securely'
  while true; do
    if run_capture "$work/ai-account-keys.json" 60 az cognitiveservices account keys list \
      --name "$account_name" --resource-group "${env_values[AZURE_RESOURCE_GROUP]}" \
      --subscription "$subscription" --output json --only-show-errors; then
      break
    fi
    if (( attempt < 4 )) &&
      ! grep -Eiq 'AuthorizationFailed|Forbidden|ResourceNotFound|AccountNotFound|BadRequest' "$work/command.err" &&
      grep -Eiq 'RequestConflict|AnotherOperationInProgress|AccountOperationInProgress|AccountProvisioningStateNotSucceeded|provisioning state.*(Accepted|Creating|Updating)|TooManyRequests|HTTP.?429|ServiceUnavailable|BadGateway|GatewayTimeout|InternalServerError|connection reset|unexpected EOF|(^|[^[:alnum:]])EOF([^[:alnum:]]|$)|timeout' "$work/command.err"; then
      printf 'Foundry account still settling; retrying key sync in %ss (attempt %s/4).\n' "$delay" "$((attempt + 1))" >&2
      RUN_TITLE='Waiting for Foundry account to settle' run_capture "$work/ai-key-wait.out" "$((delay + 5))" sleep "$delay" ||
        die 1 "Could not wait for the Foundry key retry: $RUN_ERROR"
      attempt=$((attempt + 1))
      delay=$((delay * 2))
      continue
    fi
    die 1 "Could not retrieve the Foundry API key; no key was written to Key Vault or application settings."
  done
  jq -ej --arg key "${settings[AZURE_AI_ACTIVE_KEY]}" '.[$key] | strings | select(length > 0)' \
    "$work/ai-account-keys.json" >"$work/ai-provider-key" ||
    die 1 "Azure returned no usable ${settings[AZURE_AI_ACTIVE_KEY]} Foundry account key; no key was written to Key Vault or application settings."
  chmod 600 "$work/ai-provider-key"
  rm -f -- "$work/ai-account-keys.json"

  if jq -e 'any(.[]; .name == "ai-provider-api-key")' "$work/provision-secrets.json" >/dev/null; then
    local RUN_TITLE='Comparing the current Foundry key with Key Vault'
    if ! run_capture "$work/ai-current-secret.json" 60 az keyvault secret show \
      --subscription "$subscription" --vault-name "$vault" --name ai-provider-api-key \
      --output json --only-show-errors; then
      failure_kind=$(provision_vault_failure_kind)
      if ! provision_try_fix_vault_access "$vault" "$failure_kind" 'AI provider key'; then
        provision_vault_access_failure "$vault" "$failure_kind" 'AI provider key'
      fi
      run_capture "$work/ai-current-secret.json" 60 az keyvault secret show \
        --subscription "$subscription" --vault-name "$vault" --name ai-provider-api-key \
        --output json --only-show-errors ||
        die 1 "Key Vault access was repaired but the Foundry secret could not be read; no secret value was changed."
    fi
    jq -ej '.value | strings | select(length > 0)' "$work/ai-current-secret.json" >"$work/ai-existing-key" ||
      die 1 "Key Vault returned no usable Foundry secret; inspect it before retrying. It was not replaced."
    chmod 600 "$work/ai-existing-key"
    rm -f -- "$work/ai-current-secret.json"
    if cmp -s "$work/ai-provider-key" "$work/ai-existing-key"; then
      rm -f -- "$work/ai-provider-key" "$work/ai-existing-key"
      return 0
    fi
    rm -f -- "$work/ai-existing-key"
  fi

  local RUN_TITLE='Storing the Foundry API key in Key Vault'
  if ! run_capture "$work/ai-secret-set.json" 60 az keyvault secret set \
    --subscription "$subscription" --vault-name "$vault" --name ai-provider-api-key \
    --file "$work/ai-provider-key" --output none --only-show-errors; then
    failure_kind=$(provision_vault_failure_kind)
    if [[ "$failure_kind" != authorization ]] ||
      ! provision_try_fix_vault_access "$vault" "$failure_kind" 'AI provider key'; then
      die 1 "Could not store the Foundry API key in Key Vault. Confirm this identity has secret set permission; the key was not written to azd settings or logs."
    fi
    run_capture "$work/ai-secret-set.json" 60 az keyvault secret set \
      --subscription "$subscription" --vault-name "$vault" --name ai-provider-api-key \
      --file "$work/ai-provider-key" --output none --only-show-errors ||
      die 1 "Key Vault access was repaired but the Foundry API key could not be stored. The key was not written to azd settings or logs."
  fi
  rm -f -- "$work/ai-provider-key" "$work/ai-secret-set.json"
  printf '%s\n' 'Stored the Foundry API key in Key Vault.'
}

provision_context() {
  local tool
  for tool in az azd; do require "$tool"; done
  cd "$root"
  settings_load
  [[ -z "$SETTINGS_ERROR" ]] || die 1 "$SETTINGS_ERROR"
  if [[ "$command_name" != deprovision && "$create_resource_group" != true &&
    -z "${AZETHEL_TUI_SOCKET:-}" && "$rich" == true && -t 0 && -t 2 ]] &&
    [[ -z "${env_values[AZURE_ENV_NAME]:-}" || -z "${env_values[AZURE_SUBSCRIPTION_ID]:-}" ||
    -z "${env_values[AZURE_TENANT_ID]:-}" || -z "${env_values[AZURE_RESOURCE_GROUP]:-}" ]]; then
    printf 'Azure target setup is incomplete. Select an existing resource group and confirm the target to continue.\n'
    ui_azure_targets missing
  fi
  [[ -n "${env_values[AZURE_ENV_NAME]:-}" ]] ||
    die 2 "Select an azd environment first. Run ./azethel menu -> Select Azure targets, or azd env select <name>."
  if [[ "$create_resource_group" != true && -z "${env_values[AZURE_RESOURCE_GROUP]:-}" ]]; then
    die 2 "No resource group is saved in the selected azd environment. Run ./azethel menu -> Select Azure targets, or azd env set AZURE_RESOURCE_GROUP <existing-group>."
  fi
  provision_run 30 "Verifying the selected Azure context" az account show --output json --only-show-errors
  jq -e -L "$root/scripts/filters" \
    --arg subscription "${env_values[AZURE_SUBSCRIPTION_ID]-}" --arg tenant "${env_values[AZURE_TENANT_ID]-}" '
    include "checks"; azure_context($subscription; $tenant) | all(.checks[]; .status == "PASS")' \
    "$work/provision.out" >/dev/null ||
    die 2 "Select matching AZURE_SUBSCRIPTION_ID and AZURE_TENANT_ID in azd and the active Azure CLI context; run diagnose --check-azure."
}

provision_confirm() {
  local action='Create billable infrastructure'
  local foundry_access='grant Foundry User to the deployment identity'
  [[ "$1" != true ]] || action='Create the resource group and billable infrastructure'
  if [[ "${remove_foundry_user_role:-false}" == true ]]; then
    foundry_access='remove the deployment identity project-scoped Foundry User assignment'
  elif [[ "${skip_foundry_user_role:-false}" == true ]]; then
    foundry_access='do not create a Foundry User assignment (preserve any existing assignment)'
  fi
  local prompt="$action in ${env_values[AZURE_RESOURCE_GROUP]} (${env_values[AZURE_SUBSCRIPTION_ID]}; app: ${settings[AZURE_LOCATION]}, AI: ${settings[AZURE_AI_LOCATION]}, models: ${settings[AZURE_AI_EMBEDDING_MODEL_NAME]} (${settings[AZURE_AI_EMBEDDING_SKU_NAME]}/${settings[AZURE_AI_EMBEDDING_CAPACITY]}) and ${settings[AZURE_AI_INFERENCE_MODEL_NAME]} (${settings[AZURE_AI_INFERENCE_SKU_NAME]}/${settings[AZURE_AI_INFERENCE_CAPACITY]}); model usage is metered separately; grant AKS cluster-admin access to $cluster_admin_id ($cluster_admin_source); $foundry_access; configure PostgreSQL extensions and AKS managed HTTPS/Gateway API; register subscription-wide DefaultDomainPreview only if needed; applications are not deployed)?"
  [[ "$yes" != true && "${confirmed:-false}" != true ]] || return 0
  [[ -n "${AZETHEL_TUI_SOCKET:-}" || ( "$rich" == true && -t 0 ) ]] ||
    die 2 "$prompt Run interactively or rerun with --yes to confirm."
  ui_prompt confirm "$prompt" || exit 130
  confirmed=true
}

provision_remove_foundry_user_role() {
  local scope=$1 principal=$2 role='53ca6127-db72-4b80-b1b0-d745d6d5456d'
  local prefix assignment_id assignment_name
  [[ "$scope" =~ ^/subscriptions/[0-9a-fA-F-]{36}/resourceGroups/[^/]+/providers/Microsoft\.CognitiveServices/accounts/[^/]+/projects/[^/]+$ ]] ||
    die 1 "The saved Foundry project ID is invalid; the Foundry User assignment was not removed."
  provision_run 60 "Checking the project-scoped Foundry User assignment" \
    az role assignment list --scope "$scope" --output json --only-show-errors
  jq -e 'type == "array" and all(.[]; type == "object")' "$work/provision.out" >/dev/null ||
    die 1 "Azure returned an invalid role-assignment list; the Foundry User assignment was not removed."
  prefix="${scope%/}/providers/Microsoft.Authorization/roleAssignments/"
  jq -r --arg scope "$scope" --arg principal "$principal" --arg role "$role" '
    .[] |
    select((.scope | strings | ascii_downcase) == ($scope | ascii_downcase)) |
    select((.principalId | strings | ascii_downcase) == ($principal | ascii_downcase)) |
    select((.roleDefinitionId | strings | ascii_downcase | endswith($role))) |
    .id | strings | select(length > 0)
  ' "$work/provision.out" >"$work/foundry-user-role-assignment-ids" ||
    die 1 "Could not safely identify the Foundry User assignment; no role assignments were removed."
  if [[ ! -s "$work/foundry-user-role-assignment-ids" ]]; then
    printf '%s\n' 'No matching project-scoped Foundry User assignment exists; nothing was removed.'
    return
  fi
  while IFS= read -r assignment_id; do
    assignment_name=${assignment_id##*/}
    [[ "${assignment_id,,}" == "${prefix,,}"* &&
      "$assignment_name" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] ||
      die 1 "Azure returned an unexpected role-assignment ID; no further assignments were removed."
    provision_run 60 "Removing the deployment identity Foundry User assignment" \
      az role assignment delete --ids "$assignment_id" --output none --only-show-errors
    printf '%s\n' 'Removed the deployment identity project-scoped Foundry User assignment.'
  done <"$work/foundry-user-role-assignment-ids"
}

provision_preflight_issues() {
  local name status detail blocked=false
  while IFS= read -r -d '' name && IFS= read -r -d '' status && IFS= read -r -d '' detail; do
    case "$status:$name" in
      PASS:*) continue ;;
      UNKNOWN:*'vCPU quota') status=WARN; detail+=' Azure will enforce quota during provisioning.' ;;
      *) blocked=true ;;
    esac
    printf '  - %s %s: %s\n' "$status" "$name" "$detail"
  done <"$work/preflight-checks.records"
  [[ "$blocked" == false ]]
}

provision_permissions() {
  local scope=$1
  local RUN_TITLE='Checking Azure permissions'
  if run_capture "$work/preflight-permissions.json" 60 az rest --method get \
    --url "https://management.azure.com$scope/providers/Microsoft.Authorization/permissions?api-version=2022-04-01" \
    --output json --only-show-errors &&
    jq -e '.value | type == "array"' "$work/preflight-permissions.json" >/dev/null 2>&1; then
    if [[ "$verbose" == true ]]; then
      printf '%s\n' 'Effective permissions metadata is readable; provider validation still checks planned operations.'
    fi
  else
    printf '%s\n' 'Warning: effective permissions could not be enumerated; continuing to provider validation. No access is being assumed or granted.'
  fi
}

provision_group_preflight() {
  local group=$1 blocked=false state
  local RUN_TITLE='Checking resource-group prerequisites'
  if [[ "$verbose" == true ]]; then printf '%s\n' 'Stage 2: resource-group preflight'; fi
  provision_permissions "/subscriptions/$subscription/resourceGroups/$group"
  if run_capture "$work/preflight-group.json" 60 az group show --name "$group" \
    --subscription "$subscription" --output json --only-show-errors; then
    state=$(jq -r '.properties.provisioningState // "Unknown"' "$work/preflight-group.json")
    case "$state" in
      Succeeded) ;;
      Deleting|Failed|Canceled)
        printf '  - FAIL resource group: %s; finish or repair the existing operation before provisioning.\n' "$state"
        blocked=true ;;
      *) printf 'Warning: resource group state is %s; provider validation must confirm readiness.\n' "$state" ;;
    esac
  elif grep -Eiq 'ResourceGroupNotFound|ResourceGroupNotFoundForSubscription' "$work/command.err"; then
    printf '  - FAIL resource group: %s does not exist. Use ./azethel provision --create-resource-group for a new group, or ./azethel create-or-use <group>.\n' "$group"
    blocked=true
  else
    printf '%s\n' 'Warning: resource group metadata could not be read; provider validation must confirm the target exists and is accessible.'
  fi
  if run_capture "$work/preflight-deleted-vaults.json" 60 az keyvault list-deleted \
    --subscription "$subscription" --resource-type vault --output json --only-show-errors &&
    jq -e 'type == "array"' "$work/preflight-deleted-vaults.json" >/dev/null 2>&1; then
    if jq -e --arg scope "/subscriptions/$subscription/resourceGroups/$group/providers/Microsoft.KeyVault/vaults/" \
      --arg environment "${env_values[AZURE_ENV_NAME]}" '
      any(.[]; ((.properties.vaultId // "" | ascii_downcase) | startswith($scope | ascii_downcase)) and
        .properties.tags.project == "azethel" and .properties.tags.environment == $environment)' \
      "$work/preflight-deleted-vaults.json" >/dev/null; then
      printf '%s\n' '  - FAIL soft-deleted Key Vault: the selected deployment has retained vault names. Review and finish this lifetime with ./azethel deprovision, then use ./azethel provision --create-resource-group for a fresh group and resource names. No vault was recovered or purged.'
      blocked=true
    fi
  else
    printf '%s\n' 'Warning: soft-deleted vaults could not be inspected; provider validation may still report a retained-name conflict.'
  fi
  [[ "$blocked" == false ]] || die 2 'Resource-group preflight found unrepaired blockers. No infrastructure deployment was attempted.'
}

provision_validate() {
  local postgres=$1 enable_managed_https=${2:-false} grant_foundry_user_role=${3:-true}
  settings_write_infrastructure_parameters "$postgres" "$work/validation-parameters.json" \
    "$enable_managed_https" "$grant_foundry_user_role" ||
    die 1 "Cannot prepare infrastructure validation parameters."
  provision_run 180 "Validating infrastructure parameters and Azure deployment permissions (PostgreSQL: $postgres)" \
    az deployment group validate --subscription "${env_values[AZURE_SUBSCRIPTION_ID]}" \
    --resource-group "${env_values[AZURE_RESOURCE_GROUP]}" --template-file "$work/provision-template.json" \
    --parameters "@$work/validation-parameters.json" --validation-level Provider --output json --only-show-errors
  jq -e 'type == "object" and .error == null and .properties.error == null and
    .properties.provisioningState == "Succeeded"' "$work/provision.out" >/dev/null ||
    die 1 "Azure did not return a successful infrastructure validation; no further steps were attempted."
}

provision_managed_domain_feature_state() {
  provision_run 60 "Checking AKS DefaultDomainPreview feature registration" \
    az feature show --namespace Microsoft.ContainerService --name DefaultDomainPreview \
    --subscription "$subscription" --query properties.state --output tsv --only-show-errors
  local state
  state=$(<"$work/provision.out")
  case "$state" in
    Registered|NotRegistered|Unregistered|Registering|Pending|Failed) printf '%s' "$state" ;;
    *) die 1 "Azure returned an unexpected DefaultDomainPreview feature state; no feature registration or infrastructure deployment was attempted." ;;
  esac
}

provision_enable_managed_domain() {
  local register=$1 state deadline=$((SECONDS + 1800))
  if [[ "$register" == true ]]; then
    provision_run 60 "Registering subscription-wide AKS DefaultDomainPreview" \
      az feature register --namespace Microsoft.ContainerService --name DefaultDomainPreview \
      --subscription "$subscription" --output none --only-show-errors
  fi
  while true; do
    provision_run 60 "Checking AKS DefaultDomainPreview registration" \
      az feature show --namespace Microsoft.ContainerService --name DefaultDomainPreview \
      --subscription "$subscription" --query properties.state --output tsv --only-show-errors
    state=$(<"$work/provision.out")
    [[ "$state" == Registered ]] && break
    case "$state" in
      NotRegistered|Unregistered|Registering|Pending|Failed) ;;
      *) die 1 "Azure returned an unexpected DefaultDomainPreview feature state; AKS provisioning was not attempted." ;;
    esac
    (( SECONDS < deadline )) ||
      die 1 "Timed out waiting for subscription-wide DefaultDomainPreview registration. Inspect the feature state and retry."
    RUN_TITLE='Waiting for AKS DefaultDomainPreview registration' run_capture "$work/provision-wait.out" 20 sleep 15 ||
      die 1 "Could not wait for DefaultDomainPreview registration: $RUN_ERROR"
  done
  provision_run 3600 "Refreshing Microsoft.ContainerService provider registration for AKS managed HTTPS" \
    az provider register --namespace Microsoft.ContainerService --subscription "$subscription" --wait
  provision_run 120 "Verifying Microsoft.ContainerService provider registration" \
    az provider show --namespace Microsoft.ContainerService --subscription "$subscription" --output json --only-show-errors
  jq -e '(.namespace | ascii_downcase) == "microsoft.containerservice" and
    .registrationState == "Registered"' "$work/provision.out" >/dev/null ||
    die 1 "Azure did not confirm Microsoft.ContainerService registration after enabling DefaultDomainPreview."
}

provision_configure_postgres_extensions() {
  local server=${env_values[POSTGRES_SERVER_NAME]:-} current merged
  [[ -n "$server" ]] || die 1 "The selected azd environment is missing POSTGRES_SERVER_NAME after provisioning."
  provision_timeline_start extensions 'Enable PostgreSQL extensions'
  provision_run 60 "Reading PostgreSQL extension allowlist" \
    az postgres flexible-server parameter show --name azure.extensions --server-name "$server" \
    --resource-group "${env_values[AZURE_RESOURCE_GROUP]}" --subscription "$subscription" \
    --output json --only-show-errors
  jq -e '(.value | type == "string") and
    (.allowedValues |
      (if type == "array" then map(strings) else strings | split(",") end) |
      map(gsub("^\\s+|\\s+$"; "") | ascii_downcase) |
      index("uuid-ossp") != null and index("vector") != null)' "$work/provision.out" >/dev/null ||
    die 1 "Azure did not confirm that PostgreSQL supports both uuid-ossp and vector; no extension configuration was changed."
  current=$(jq -er '.value' "$work/provision.out")
  merged=$(jq -nr --arg current "$current" '
    ($current | split(",") | map(gsub("^\\s+|\\s+$"; "") | select(length > 0))) as $existing |
    reduce ["uuid-ossp", "vector"][] as $required
      ($existing; if any(.[]; ascii_downcase == $required) then . else . + [$required] end) |
    join(",")') ||
    die 1 "Could not safely merge the PostgreSQL extension allowlist."
  if [[ "${current//[[:space:]]/}" != "${merged//[[:space:]]/}" ]]; then
    provision_run 120 "Allowlisting PostgreSQL uuid-ossp and vector extensions" \
      az postgres flexible-server parameter set --name azure.extensions --value "$merged" \
      --server-name "$server" --resource-group "${env_values[AZURE_RESOURCE_GROUP]}" \
      --subscription "$subscription" --output none --only-show-errors
  fi
  provision_run 60 "Verifying PostgreSQL extension allowlist" \
    az postgres flexible-server parameter show --name azure.extensions --server-name "$server" \
    --resource-group "${env_values[AZURE_RESOURCE_GROUP]}" --subscription "$subscription" \
    --output json --only-show-errors
  jq -e '(.value | split(",") | map(gsub("^\\s+|\\s+$"; "") | ascii_downcase)) as $extensions |
    (["uuid-ossp", "vector"] | all(. as $required | any($extensions[]; . == $required))) and
    .isConfigPendingRestart == false' "$work/provision.out" >/dev/null ||
    die 1 "PostgreSQL did not confirm both required extensions are enabled without a pending restart."
  provision_timeline_done
}

provision_verify_managed_aks() {
  provision_run 120 "Verifying AKS managed HTTPS and Gateway API configuration" \
    az aks show --name "${env_values[AKS_CLUSTER_NAME]}" --resource-group "${env_values[AZURE_RESOURCE_GROUP]}" \
    --subscription "$subscription" --output json --only-show-errors
  jq -e '
    (.ingressProfile.gatewayApi // .ingressProfile.gatewayAPI) as $gateway |
    (.ingressProfile.webAppRouting.gatewayApiImplementations //
      .ingressProfile.webAppRouting.gatewayAPIImplementations) as $implementations |
    ((.provisioningState // .properties.provisioningState) == "Succeeded") and
    $gateway.installation == "Standard" and
    .ingressProfile.webAppRouting.enabled == true and
    .ingressProfile.webAppRouting.defaultDomain.enabled == true and
    .ingressProfile.webAppRouting.nginx.defaultIngressControllerType == "None" and
    $implementations.appRoutingIstio.mode == "Enabled"
  ' "$work/provision.out" >/dev/null ||
    die 1 "AKS did not confirm the requested managed HTTPS, Gateway API and Istio application-routing configuration."
}

provision_register_providers() {
  local namespace state
  while IFS=$'\t' read -r namespace state; do
    [[ "$state" == Registered ]] && continue
    provision_run 3600 "Registering Azure resource provider $namespace (waiting for completion)" \
      az provider register --namespace "$namespace" --subscription "$subscription" --wait
    provision_run 120 "Verifying Azure resource provider $namespace registration" \
      az provider show --namespace "$namespace" --subscription "$subscription" --output json --only-show-errors
      jq -e --arg namespace "$namespace" \
        '(.namespace | ascii_downcase) == ($namespace | ascii_downcase) and
         .registrationState == "Registered"' "$work/provision.out" >/dev/null ||
      die 1 "Azure did not confirm $namespace registration. Some earlier provider registrations may have completed; no environment settings or infrastructure deployment were attempted."
  done < <(jq -r '.[] | [.namespace, .registrationState] | @tsv' "$work/provider-registration.json")
}

provision_deployed() {
  local module key id suffix
  local -a modules=(network shared identities aks foundry) keys=()
  [[ "$skip_postgres" == true ]] || modules+=(postgres)
  for module in "${modules[@]}"; do
    provision_run 60 "Checking the completed $module deployment" \
      az deployment group show --name "$module" --subscription "${env_values[AZURE_SUBSCRIPTION_ID]}" \
      --resource-group "${env_values[AZURE_RESOURCE_GROUP]}" --output json --only-show-errors
    jq -e '.properties.provisioningState == "Succeeded" and
      (.properties.outputs | type == "object")' "$work/provision.out" >/dev/null ||
      die 1 "The $module deployment has not succeeded; inspect its Azure deployment operations."
    cp "$work/provision.out" "$work/deployed-module.json"
    case "$module" in
      network)
        keys=(vnetId)
        [[ "$skip_postgres" == true ]] || keys+=(postgresDnsZoneId postgresDnsLinkId) ;;
      shared) keys=(registryId vaultId storageId workspaceId) ;;
      identities) keys=(clusterIdentityId kubeletIdentityId runtimeIdentityId bootstrapIdentityId) ;;
      aks)
        keys=(clusterId)
        if [[ "$command_name" == provision ]]; then
          jq -e --arg expected "$cluster_admin_id" '.properties.outputs.clusterAdminPrincipalId.value == $expected' \
            "$work/deployed-module.json" >/dev/null ||
            die 1 "The AKS deployment did not confirm the expected RBAC Cluster Admin recipient $cluster_admin_id."
        fi ;;
      foundry) keys=(foundryAccountId foundryProjectId embeddingDeploymentId inferenceDeploymentId
        privateEndpointId privateDnsZoneGroupId) ;;
      postgres) keys=(serverId bootstrapAdministratorId) ;;
    esac
    for key in "${keys[@]}"; do
      id=$(jq -er --arg key "$key" '.properties.outputs[$key].value |
        strings | select(startswith("/subscriptions/"))' "$work/deployed-module.json") ||
        die 1 "The $module deployment is missing the expected $key resource ID."
      provision_run 60 "Checking deployed resource $module/$key" \
        az resource show --ids "$id" --subscription "${env_values[AZURE_SUBSCRIPTION_ID]}" --output json --only-show-errors
      jq -e --arg id "$id" '(.id | ascii_downcase) == ($id | ascii_downcase) and
        (.properties.provisioningState == null or .properties.provisioningState == "Succeeded")' \
        "$work/provision.out" >/dev/null ||
        die 1 "The $module/$key resource is missing or not successfully provisioned."
      if [[ "$command_name" == provision ]]; then
        changes_record observed 'Verified deployed resource' azure "$id"
      fi
    done
    if [[ "$module" == foundry ]]; then
      for key in privateDnsZoneIds privateDnsLinkIds; do
        suffix='/privatednszones/privatelink.openai.azure.com'
        [[ "$key" != privateDnsLinkIds ]] || suffix+='/virtualnetworklinks/aks-network'
        jq -e --arg key "$key" --arg suffix "$suffix" \
          '(.properties.outputs[$key].value | type == "array" and
            all(.[]; type == "string" and startswith("/subscriptions/")) and
            any(.[]; ascii_downcase | endswith($suffix)))' \
          "$work/deployed-module.json" >/dev/null ||
          die 1 "The Foundry deployment is missing the expected $key resources."
        jq -r --arg key "$key" '.properties.outputs[$key].value[]' \
          "$work/deployed-module.json" >"$work/foundry-resource-ids"
        while IFS= read -r id; do
          provision_run 60 "Checking deployed resource foundry/$key" \
            az resource show --ids "$id" --subscription "${env_values[AZURE_SUBSCRIPTION_ID]}" --output json --only-show-errors
          jq -e --arg id "$id" '(.id | ascii_downcase) == ($id | ascii_downcase) and
            (.properties.provisioningState == null or .properties.provisioningState == "Succeeded")' \
            "$work/provision.out" >/dev/null ||
            die 1 "A Foundry private DNS resource is missing or not successfully provisioned."
          if [[ "$command_name" == provision ]]; then
            changes_record observed 'Verified deployed resource' azure "$id"
          fi
        done <"$work/foundry-resource-ids"
      done
    fi
  done
  printf '%s\n' 'Deployed infrastructure checks passed.'
  if [[ "$verbose" == true ]]; then printf '%s\n' 'Application health and configuration drift were not checked.'; fi
}

command_provision() {
  local key reference vault='' confirmed=false
  local subscription group group_missing=false postgres=true
  local secret_metadata_checked=false provisioning_principal_type=''
  local managed_domain_state='' managed_domain_enabled=false managed_domain_needs_registration=false
  local managed_domain_register=false grant_foundry_user_role=true
  local -a required_vault_secrets=()
  local deployer_id cluster_admin_id cluster_admin_source='deployment identity'
  local timeline_id='' timeline_label=''
  provision_timeline_init
  if [[ "${skip_foundry_user_role:-false}" == true ||
    "${remove_foundry_user_role:-false}" == true ]]; then grant_foundry_user_role=false; fi
  provision_timeline_start target 'Check Azure target and settings'
  provision_context
  vault=${env_values[KEY_VAULT_NAME]:-}
  [[ "${settings[AZURE_AI_MODE]}" == managed ]] ||
    die 2 "Infrastructure provisioning currently supports only AZURE_AI_MODE=managed; choose it explicitly or use diagnose for non-managed AI targets."
  [[ "${settings[AZURE_AI_ACTIVE_KEY]}" == key1 || "${settings[AZURE_AI_ACTIVE_KEY]}" == key2 ]] ||
    die 2 "AZURE_AI_ACTIVE_KEY must be key1 or key2; no Azure changes were made."
  settings_check_cluster_admin_override ||
    die 2 "AKS_CLUSTER_ADMIN_PRINCIPAL_ID must be an Entra object ID (UUID), or empty to use the deployment identity."
  case "$(jq -r '.user.type // empty' "$work/provision.out")" in
    user) provisioning_principal_type=User ;;
    servicePrincipal) provisioning_principal_type=ServicePrincipal ;;
    *) provisioning_principal_type='' ;;
  esac
  if [[ "$command_name" == validate && "$skip_postgres_set" == false && "${env_values[PROVISION_POSTGRES]-}" == false ]]; then
    skip_postgres=true
  fi
  if ! preflight_identity "${env_values[AZURE_SUBSCRIPTION_ID]}" "${env_values[AZURE_TENANT_ID]}"; then
    die 2 "Cannot verify matching Azure CLI and azd deployment identities. Sign in to both with the same account/tenant and run diagnose."
  fi
  deployer_id=$(jq -er '.oid' "$work/preflight-az-principal.json") ||
    die 1 "Cannot read the verified deployment identity."
  cluster_admin_id=${env_values[AKS_CLUSTER_ADMIN_PRINCIPAL_ID]:-$deployer_id}
  cluster_admin_id=${cluster_admin_id,,}
  if [[ -n "${env_values[AKS_CLUSTER_ADMIN_PRINCIPAL_ID]-}" ]]; then cluster_admin_source='override'; fi
  subscription=${env_values[AZURE_SUBSCRIPTION_ID]}
  if [[ "$command_name" == provision ]]; then
    printf 'AKS RBAC Cluster Admin recipient: %s (%s); deployer: %s.\n' "$cluster_admin_id" "$cluster_admin_source" "$deployer_id"
  fi
  provision_run 60 "Checking required Azure resource provider registrations" \
    az provider list --subscription "${env_values[AZURE_SUBSCRIPTION_ID]}" --output json --only-show-errors
  if ! jq -es -L "$root/scripts/filters" '
      include "checks"; (if length == 1 then .[0] else null end) | provider_states |
      length > 0 and all(.[]; .registrationState == "Registered" or
        .registrationState == "NotRegistered" or .registrationState == "Registering")' \
      "$work/provision.out" >/dev/null 2>&1; then
    die 2 "Cannot safely verify the required Azure resource providers. Inspect az provider list for the selected subscription; no registrations, settings or resource deployments were attempted."
  fi
  jq -es -L "$root/scripts/filters" '
    include "checks"; (if length == 1 then .[0] else null end) | provider_states' \
    "$work/provision.out" >"$work/provider-registration.json" ||
    die 2 "Cannot interpret Azure resource provider registration state; no registrations or resource deployments were attempted."
  managed_domain_state=$(provision_managed_domain_feature_state)
  case "$managed_domain_state" in
    Registered) managed_domain_enabled=true ;;
    NotRegistered|Unregistered|Registering|Pending|Failed)
      managed_domain_needs_registration=true
      case "$managed_domain_state" in
        NotRegistered|Unregistered|Failed) managed_domain_register=true ;;
      esac ;;
  esac
  if [[ "$command_name" == validate ]] && ! jq -e 'all(.[]; .registrationState == "Registered")' \
    "$work/provider-registration.json" >/dev/null; then
    die 2 "One or more required Azure resource providers are not registered. Run ./azethel provision to register them after confirmation, or use ./azethel az provider register for a separate explicit registration."
  fi
  reference=${env_values[POSTGRES_ADMIN_PASSWORD]-}
  if [[ "$command_name" == provision && "$skip_postgres" != true && -z "$reference" ]]; then
    require openssl
    require tr
  fi
  if [[ -n "$reference" ]] && ! jq -en --rawfile value <(printf '%s' "$reference") \
    '$value | test("^akvs://[0-9a-fA-F-]{36}/[a-zA-Z0-9-]{3,24}/[a-zA-Z0-9-]+$")' >/dev/null; then
    die 2 "POSTGRES_ADMIN_PASSWORD must be a Key Vault reference, not plaintext. Remove the local value before provisioning."
  fi
  settings_load_eu_regions || die 1 "Cannot read the EU region policy."
  settings_region_allowed "${settings[AZURE_LOCATION]}" || die 2 "Select a permitted EU application region with --location."
  settings_region_allowed "${settings[AZURE_AI_LOCATION]}" || die 2 "Select a permitted EU AI region with --ai-location."
  jq -n -L "$root/scripts/filters" \
    --arg aks "${settings[AKS_KUBERNETES_VERSION]}" --arg pg_version "${settings[POSTGRES_VERSION]}" \
    --arg pg_sku "${settings[POSTGRES_SKU_NAME]}" --arg pg_tier "${settings[POSTGRES_SKU_TIER]}" \
    --arg skip "$skip_postgres" '
    include "checks";
    {aks:$aks, pg_version:$pg_version, pg_sku:$pg_sku, pg_tier:$pg_tier, ai_mode:"managed", phase:"false", secret:""} |
    [configuration_checks | select(.name != "AI model compatibility") |
      select($skip != "true" or (.name | startswith("PostgreSQL") | not))] |
    all(.[]; .status == "PASS")' >"$work/provision-valid.json"
  jq -e '. == true' "$work/provision-valid.json" >/dev/null ||
    die 2 "Invalid infrastructure settings; run ./azethel diagnose and correct version/SKU/tier selections."
  subscription=${env_values[AZURE_SUBSCRIPTION_ID]}
  if [[ "$verbose" == true ]]; then printf '%s\n' 'Stage 1: subscription, identity and regional prerequisites'; fi
  if [[ "$create_resource_group" == true ]]; then
    provision_select_group
    if [[ "$group_missing" == true ]]; then
      reference=''
      vault=''
      env_values[KEY_VAULT_NAME]=''
      env_values[POSTGRES_ADMIN_PASSWORD]=''
    fi
  fi
  if [[ "$command_name" == provision ]]; then
    provision_permissions "/subscriptions/$subscription"
    preflight_node_prerequisites "$subscription" "${settings[AZURE_LOCATION]}"
    if [[ "$skip_postgres" != true ]]; then
      if run_capture "$work/preflight-postgres.json" 90 az postgres flexible-server list-skus \
        --location "${settings[AZURE_LOCATION]}" --subscription "$subscription" --output json --only-show-errors; then
        preflight_checks 'PostgreSQL regional SKU' 'postgres_sku_check($sku; $tier)' \
          --arg sku "${settings[POSTGRES_SKU_NAME]}" --arg tier "${settings[POSTGRES_SKU_TIER]}" "$work/preflight-postgres.json"
      else
        preflight_add 'PostgreSQL regional SKU' UNKNOWN 'The regional SKU query failed; retry or select --skip-postgres.'
      fi
    fi
    provision_preflight_issues || die 2 "Node prerequisites blocked provisioning in ${settings[AZURE_LOCATION]}. Subscription preflight found unrepaired prerequisites. Run ./azethel diagnose --location ${settings[AZURE_LOCATION]} for details. No resource group was created."
  fi
  provision_timeline_done
  provision_timeline_start keyvault 'Check Key Vault access'
  if [[ "$command_name" == provision && -n "${env_values[KEY_VAULT_NAME]:-}" ]]; then
    vault=${env_values[KEY_VAULT_NAME]}
    local vault_subject='AI provider key'
    required_vault_secrets=(ai-provider-api-key)
    if [[ "$skip_postgres" != true && -z "$reference" ]]; then
      required_vault_secrets+=(postgres-admin-password)
      vault_subject='Key Vault secret'
    fi
    provision_read_vault_secret_metadata "$vault" "$vault_subject" "${required_vault_secrets[@]}"
    secret_metadata_checked=true
    provision_timeline_done
  else
    provision_timeline_skip keyvault 'Check Key Vault access'
  fi
  provision_timeline_start validate 'Validate infrastructure'
  provision_run 20 "Checking the installed Bicep CLI" az bicep version
  [[ -s "$work/provision.out" ]] || die 1 "Install the Bicep CLI before provisioning."
  provision_run 60 "Compiling infrastructure before provisioning" \
    az bicep build --file "$root/infra/main.bicep" --stdout
  [[ -s "$work/provision.out" ]] || die 1 "Bicep compilation returned no template."
  cp "$work/provision.out" "$work/provision-template.json"
  [[ "$skip_postgres" != true ]] || postgres=false
  if [[ "$command_name" == provision ]] && ! jq -e 'all(.[]; .registrationState == "Registered")' \
    "$work/provider-registration.json" >/dev/null; then
    printf '%s\n' 'Subscription preflight: repairable prerequisites:'
    jq -r '.[] | select(.registrationState != "Registered") | "  - Provider \(.namespace): \(.registrationState); register and recheck."' \
      "$work/provider-registration.json"
    provision_confirm "$group_missing"
    provision_timeline_start providers 'Register required Azure resource providers'
    provision_register_providers
    provision_timeline_done
    provision_timeline_start validate 'Validate infrastructure'
  fi
  if [[ "$command_name" == provision && "$managed_domain_needs_registration" == true ]]; then
    provision_confirm "$group_missing"
    provision_timeline_start features 'Enable AKS managed HTTPS'
    provision_enable_managed_domain "$managed_domain_register"
    managed_domain_enabled=true
    provision_timeline_done
  else
    provision_timeline_skip features 'Enable AKS managed HTTPS'
  fi
  if [[ "$group_missing" == true ]]; then
    # Provider validation needs a resource group. Keep creation behind the same consent as deployment.
    provision_confirm true
    provision_run 30 "Saving the deployment lifetime target before resource creation" \
      azd env set "AZURE_RESOURCE_GROUP=$group" "AZETHEL_PENDING_RESOURCE_GROUP=$group" \
      --environment "${env_values[AZURE_ENV_NAME]}" --no-prompt
    provision_clear_outputs
    provision_run 120 "Creating resource group $group" az group create --name "$group" \
      --location "${settings[AZURE_LOCATION]}" --subscription "$subscription" --output none --only-show-errors
    provision_group_exists "$group"
    [[ "$group_missing" == false ]] || die 1 "Resource group creation was not confirmed. The saved target was retained for retry."
    provision_set AZETHEL_PENDING_RESOURCE_GROUP ""
    printf 'Resource group %s created. It is not rolled back if later steps fail.\n' "$group"
    group_missing=true
  fi
  if [[ "$command_name" == provision ]]; then
    provision_group_preflight "${env_values[AZURE_RESOURCE_GROUP]}"
  fi
  provision_validate "$postgres" "$managed_domain_enabled" "$grant_foundry_user_role"
  provision_timeline_done
  if [[ "$command_name" == validate ]]; then
    if [[ "$deployed" == true ]]; then provision_deployed; fi
    printf '%s\n' 'Infrastructure validation passed.'
    if [[ "$verbose" == true ]]; then
      printf '%s\n' 'Validation changed no Azure resources or deployment settings. PostgreSQL uses an inert placeholder; secret access, live capacity and application health were not checked.'
    fi
    return
  fi

  [[ "$group_missing" == true ]] || provision_confirm false
  provision_timeline_start settings 'Save deployment settings'
  local -a keys=(
    AZURE_LOCATION AZURE_AI_LOCATION AZURE_AI_ACTIVE_KEY AKS_KUBERNETES_VERSION
    AZURE_AI_EMBEDDING_DEPLOYMENT_NAME AZURE_AI_EMBEDDING_MODEL_NAME AZURE_AI_EMBEDDING_MODEL_VERSION
    AZURE_AI_EMBEDDING_SKU_NAME AZURE_AI_EMBEDDING_CAPACITY
    AZURE_AI_INFERENCE_DEPLOYMENT_NAME AZURE_AI_INFERENCE_MODEL_NAME AZURE_AI_INFERENCE_MODEL_VERSION
    AZURE_AI_INFERENCE_SKU_NAME AZURE_AI_INFERENCE_CAPACITY
  )
  [[ $skip_postgres == true ]] || keys+=(POSTGRES_VERSION POSTGRES_SKU_NAME POSTGRES_SKU_TIER)
  export AZURE_SUBSCRIPTION_ID="$subscription" AZURE_TENANT_ID="${env_values[AZURE_TENANT_ID]}"
  export AZURE_ENV_NAME="${env_values[AZURE_ENV_NAME]}" AZURE_RESOURCE_GROUP="${env_values[AZURE_RESOURCE_GROUP]}"
  export AZURE_PRINCIPAL_ID="$deployer_id" AKS_CLUSTER_ADMIN_PRINCIPAL_ID="${env_values[AKS_CLUSTER_ADMIN_PRINCIPAL_ID]-}"
  if [[ "$create_resource_group" == true ]]; then
    provision_set AZETHEL_PENDING_RESOURCE_GROUP ""
  fi
  for key in "${keys[@]}"; do
    provision_set "$key" "${settings[$key]}"
    # azd loads environment variables before its .env; keep both sources aligned.
    export "$key=${settings[$key]}"
  done
  provision_set ENABLE_MANAGED_HTTPS "$managed_domain_enabled"
  export ENABLE_MANAGED_HTTPS="$managed_domain_enabled"
  provision_set GRANT_FOUNDRY_USER_ROLE "$grant_foundry_user_role"
  export GRANT_FOUNDRY_USER_ROLE="$grant_foundry_user_role"
  provision_timeline_done
  if [[ "$skip_postgres" == true ]]; then
    provision_timeline_skip dependencies 'Deploy shared services (Key Vault)'
    provision_timeline_skip secret 'Prepare PostgreSQL secret'
    provision_timeline_start deploy 'Provision infrastructure'
    provision_set PROVISION_BOOTSTRAP_ONLY false
    provision_set PROVISION_POSTGRES false
    export PROVISION_BOOTSTRAP_ONLY=false PROVISION_POSTGRES=false POSTGRES_ADMIN_PASSWORD=''
    export POSTGRES_VERSION="${setting_defaults[POSTGRES_VERSION]}" POSTGRES_SKU_NAME="${setting_defaults[POSTGRES_SKU_NAME]}"
    export POSTGRES_SKU_TIER="${setting_defaults[POSTGRES_SKU_TIER]}"
    provision_run 3600 "Provisioning infrastructure without PostgreSQL" azd provision --no-prompt
  else
    if [[ -z "$reference" ]]; then
      vault=${env_values[KEY_VAULT_NAME]-}
      if [[ -z "$vault" ]]; then
        # PostgreSQL needs an azd Key Vault reference, so bootstrap shared services
        # (including Key Vault) first before provisioning AKS, Foundry and PostgreSQL once.
        provision_timeline_start dependencies 'Deploy shared services (Key Vault)'
        provision_set PROVISION_BOOTSTRAP_ONLY true
        provision_set PROVISION_POSTGRES false
        provision_set POSTGRES_ADMIN_PASSWORD ""
        export PROVISION_BOOTSTRAP_ONLY=true PROVISION_POSTGRES=false POSTGRES_ADMIN_PASSWORD=''
        provision_run 3600 "Deploying shared services (Key Vault) before PostgreSQL" azd provision --no-prompt
        provision_set PROVISION_BOOTSTRAP_ONLY false
        provision_set PROVISION_POSTGRES true
        export PROVISION_BOOTSTRAP_ONLY=false PROVISION_POSTGRES=true
        provision_sync_outputs shared-only
        vault=${env_values[KEY_VAULT_NAME]:-}
        provision_timeline_done
      else
        provision_timeline_skip dependencies 'Deploy shared services (Key Vault)'
      fi
      provision_timeline_start secret 'Prepare PostgreSQL secret'
      if [[ "$secret_metadata_checked" != true ]]; then
        # New environments cannot check effective vault access until dependencies create the vault.
        provision_read_vault_secret_metadata "$vault" 'PostgreSQL password' postgres-admin-password ai-provider-api-key
        secret_metadata_checked=true
      fi
      if ! jq -e 'any(.[]; .name == "postgres-admin-password")' "$work/provision-secrets.json" >/dev/null; then
        # The random value is never a shell variable, argument, environment value or log.
        if ! { printf 'Az9!'; openssl rand -base64 48; } | tr -d '\n' >"$work/postgres-password"; then
          die 1 "Could not generate the PostgreSQL credential; no secret was stored."
        fi
        chmod 600 "$work/postgres-password"
        provision_run 60 "Storing a generated PostgreSQL administrator secret in Key Vault" \
          az keyvault secret set --subscription "$subscription" --vault-name "$vault" \
          --name postgres-admin-password --file "$work/postgres-password" --output none --only-show-errors
        rm -- "$work/postgres-password"
      fi
      reference="akvs://$subscription/$vault/postgres-admin-password"
    else
      provision_timeline_skip dependencies 'Deploy shared services (Key Vault)'
      provision_timeline_start secret 'Prepare PostgreSQL secret'
    fi
    provision_set PROVISION_BOOTSTRAP_ONLY false
    export PROVISION_BOOTSTRAP_ONLY=false
    provision_set POSTGRES_ADMIN_PASSWORD "$reference"
    export POSTGRES_ADMIN_PASSWORD="$reference"
    provision_set PROVISION_POSTGRES true
    export PROVISION_POSTGRES=true
    provision_timeline_done
    provision_timeline_start deploy 'Provision infrastructure'
    provision_run 3600 "Provisioning infrastructure including PostgreSQL" azd provision --no-prompt
  fi
  provision_sync_outputs full
  vault=${vault:-${env_values[KEY_VAULT_NAME]:-}}
  provision_timeline_done
  if [[ "${remove_foundry_user_role:-false}" == true ]]; then
    provision_remove_foundry_user_role "${env_values[AI_PROJECT_ID]:-}" "$deployer_id"
  fi
  if [[ "$skip_postgres" != true ]]; then
    provision_configure_postgres_extensions
  else
    provision_timeline_skip extensions 'Enable PostgreSQL extensions'
  fi
  provision_timeline_start ai-key 'Sync Foundry API key to Key Vault'
  provision_sync_ai_provider_key "$vault"
  provision_timeline_done
  provision_timeline_start verify 'Verify deployed resources'
  provision_deployed
  provision_verify_managed_aks
  provision_timeline_done
  printf 'Assigned AKS RBAC Cluster Admin to %s (%s).\n' "$cluster_admin_id" "$cluster_admin_source"
  printf '%s\n' 'Infrastructure provisioning completed. Applications were not deployed.'
  if [[ "$verbose" == true ]]; then
    printf '%s\n' 'Workload preflight is separate: run ./azethel deploy --check on an environment with PostgreSQL.'
  fi
}

deprovision_purge_vaults() {
  local group=$1 subscription=$2 vault location protected
  provision_run 60 "Listing soft-deleted Key Vaults in the selected subscription" \
    az keyvault list-deleted --resource-type vault --subscription "$subscription" --output json --only-show-errors
  jq -r --arg prefix "/subscriptions/$subscription/resourceGroups/$group/providers/Microsoft.KeyVault/vaults/" \
    --arg environment "${env_values[AZURE_ENV_NAME]}" '
    if type != "array" then error("expected a list of deleted vaults") else .[] end |
    select(.properties.tags.project == "azethel" and .properties.tags.environment == $environment) |
    select((.properties.vaultId | ascii_downcase) | startswith($prefix | ascii_downcase)) |
    if (.name | test("^[a-zA-Z][a-zA-Z0-9-]{1,22}[a-zA-Z0-9]$")) and
       (.properties.vaultId | ascii_downcase) == (($prefix + .name) | ascii_downcase) and
       (.properties.location | test("^[a-zA-Z0-9]+$")) and
       (.properties.purgeProtectionEnabled | type == "boolean")
    then [.name, .properties.location, .properties.purgeProtectionEnabled] | @tsv
    else error("invalid matching deleted vault metadata") end
  ' "$work/provision.out" >"$work/deleted-vaults.tsv" 2>/dev/null ||
    die 1 "Could not safely identify deleted Key Vaults; no vaults were purged."
  if [[ ! -s "$work/deleted-vaults.tsv" ]]; then
    printf '%s\n' 'No matching soft-deleted azEthel Key Vaults were found.'
    return
  fi
  while IFS=$'\t' read -r vault location protected; do
    if [[ "$protected" == true ]]; then
      printf 'Key Vault %s remains soft-deleted: Azure purge protection requires waiting for retention to expire.\n' "$vault" >&2
      purge_blocked=true
      continue
    fi
    provision_run 300 "Permanently purging Key Vault $vault ($location)" \
      az keyvault purge --name "$vault" --location "$location" --subscription "$subscription" --output none --only-show-errors
    printf 'Purged Key Vault %s.\n' "$vault"
  done <"$work/deleted-vaults.tsv"
}

deprovision_purge_cognitive_accounts() {
  local group=$1 subscription=$2 account location
  provision_run 60 "Listing soft-deleted Cognitive Services/Foundry accounts in the selected subscription" \
    az cognitiveservices account list-deleted --subscription "$subscription" --output json --only-show-errors
  jq -r --arg subscription "$subscription" --arg group "$group" \
    --arg environment "${env_values[AZURE_ENV_NAME]}" '
    if type != "array" then error("expected a list of deleted Cognitive Services accounts") else .[] end |
    select((.tags | type == "object") and .tags.project == "azethel" and .tags.environment == $environment) |
    select((.id | ascii_downcase) |
      (startswith(("/subscriptions/" + $subscription + "/providers/microsoft.cognitiveservices/locations/") | ascii_downcase) and
       contains(("/resourcegroups/" + $group + "/deletedaccounts/") | ascii_downcase))) |
    if (.name | type == "string" and test("^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}[a-zA-Z0-9]$")) and
       (.location | type == "string" and test("^[a-zA-Z0-9]+$")) and
       (.id | ascii_downcase) == (("/subscriptions/" + $subscription + "/providers/Microsoft.CognitiveServices/locations/" + .location + "/resourceGroups/" + $group + "/deletedAccounts/" + .name) | ascii_downcase)
    then [.name, .location] | @tsv
    else error("invalid matching deleted Cognitive Services account metadata") end
  ' "$work/provision.out" >"$work/deleted-cognitive-accounts.tsv" 2>/dev/null ||
    die 1 "Could not safely identify deleted Cognitive Services/Foundry accounts; no Cognitive Services/Foundry accounts were purged."
  if [[ ! -s "$work/deleted-cognitive-accounts.tsv" ]]; then
    printf '%s\n' 'No matching soft-deleted azEthel Cognitive Services/Foundry accounts were found.'
    return
  fi
  while IFS=$'\t' read -r account location; do
    provision_run 300 "Permanently purging Cognitive Services/Foundry account $account ($location)" \
      az cognitiveservices account purge --name "$account" --resource-group "$group" \
      --location "$location" --subscription "$subscription" --output none --only-show-errors
    printf 'Purged Cognitive Services/Foundry account %s.\n' "$account"
  done <"$work/deleted-cognitive-accounts.tsv"
}

command_deprovision() {
  local group subscription confirmation purge_warning='No purge.' purge_blocked=false
  provision_context
  export AZURE_ENV_NAME="${env_values[AZURE_ENV_NAME]}"
  group=${env_values[AZURE_RESOURCE_GROUP]}
  subscription=${env_values[AZURE_SUBSCRIPTION_ID]}
  printf 'Deleting %s in subscription %s removes ALL resources and data in the group.\n' "$group" "$subscription"
  if [[ "$purge" == true ]]; then
    purge_warning='Also permanently purge matching soft-deleted azEthel Key Vaults (unprotected) and Cognitive Services/Foundry accounts.'
    printf '%s\n' "$purge_warning"
  fi
  if [[ "$yes" != true ]]; then
    [[ -n "${AZETHEL_TUI_SOCKET:-}" || ( "$rich" == true && -t 0 ) ]] ||
      die 2 "Deprovision permanently deletes the selected resource group and its data. Rerun with --yes only after reviewing its contents."
    confirmation=$(ui_prompt input --header "Delete ALL resources/data in $group ($subscription)? Type the resource group name to confirm. $purge_warning" --value '') || exit 130
    [[ "$confirmation" == "$group" ]] || die 2 "Resource group confirmation did not match; nothing was deleted."
  fi
  provision_run 30 "Checking whether the selected resource group exists" \
    az group exists --name "$group" --subscription "$subscription" --output json --only-show-errors
  case "$(cat "$work/provision.out")" in
    true)
      provision_run 3600 "Deleting the selected resource group; Azure orders dependent resource removal" \
        az group delete --name "$group" --subscription "$subscription" --yes --only-show-errors
      provision_run 30 "Verifying resource group deletion" \
        az group exists --name "$group" --subscription "$subscription" --output json --only-show-errors
      [[ "$(cat "$work/provision.out")" == false ]] ||
        die 1 "Resource group deletion is not complete. Local deployment outputs were retained; inspect Azure before retrying." ;;
    false) ;;
    *) die 1 "Azure returned an invalid resource group existence response; nothing was deleted." ;;
  esac
  provision_clear_outputs
  provision_set AZETHEL_PENDING_RESOURCE_GROUP ""
  if [[ "$verbose" == true ]]; then
    printf '%s\n' 'Saved targets and sizing settings were preserved. Resources and backups outside the group were not removed.'
  fi
  if [[ "$purge" == true ]]; then
    deprovision_purge_vaults "$group" "$subscription"
    deprovision_purge_cognitive_accounts "$group" "$subscription"
    [[ "$purge_blocked" == false ]] || die 1 "Resource group removal completed, but protected Key Vaults could not be purged."
  else
    printf '%s\n' 'Soft-deleted resources were not purged and may prevent immediate name reuse.'
  fi
  printf 'Infrastructure deprovisioned. Resource group %s is absent.\n' "$group"
  printf '%s\n' 'Use ./azethel provision --create-resource-group to start a new deployment lifetime.'
}
