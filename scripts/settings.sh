#!/usr/bin/env bash

# Load repository defaults (DEFAULT_*) and shared platform sizing from
# config/settings.json. Invalid shared settings abort before reading azd.
settings_defaults_load() {
  declare -gA setting_defaults=() platform_settings=()
  local key raw
  setting_names=()
  jq -jn -L "$root/scripts/filters" 'include "configuration";
    platform_settings | to_entries[] | .key, "\u0000", .value, "\u0000"' \
    >"$work/platform-settings.records" || die 1 "Cannot load config/settings.json; correct the repository configuration."
  while IFS= read -r -d '' key && IFS= read -r -d '' raw; do
    if [[ "$key" == DEFAULT_* ]]; then
      key=${key#DEFAULT_}
      setting_names+=("$key")
      setting_defaults[$key]=$raw
    else platform_settings[$key]=$raw; fi
  done <"$work/platform-settings.records"
}

# Populate the global `eu_regions` array from the checked-in EU policy file.
# Returns 1 if the file cannot be read, contains invalid entries, or is empty.
settings_load_eu_regions() {
  local policy="$root/config/eu-data-boundary-regions.txt" line
  eu_regions=()
  if [[ ! -f "$policy" || ! -r "$policy" ]]; then
    return 1
  fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    [[ -n "$line" && "$line" != \#* ]] || continue
    [[ "$line" =~ ^[a-z0-9]+$ ]] || return 1
    eu_regions+=("$line")
  done <"$policy"
  (( ${#eu_regions[@]} > 0 ))
}

settings_region_allowed() {
  local target=$1 region
  [[ -n "$target" ]] || return 1
  for region in "${eu_regions[@]}"; do
    [[ "$region" != "$target" ]] || return 0
  done
  return 1
}

settings_environments_load() {
  if ! RUN_TITLE='Reading azd environments' run_capture "$work/environments.json" 30 \
    azd --cwd "$root" env list --output json --no-prompt; then
    SETTINGS_ERROR="Cannot read azd environments: $RUN_ERROR"
    return 1
  fi
  if ! jq -es 'length == 1 and (.[0] | type == "array" and
    all(.[]; (.IsDefault | type == "boolean") and
      (.Name | type == "string" and length > 0 and (test("[[:cntrl:]]") | not))) and
    ([.[] | select(.IsDefault)] | length <= 1) and
    (group_by(.Name) | all(.[]; length == 1)))' "$work/environments.json" >/dev/null 2>&1; then
    SETTINGS_ERROR='Invalid or ambiguous azd environments; use azd env list to inspect them.'
    return 1
  fi
}

settings_load() {
  declare -gA settings=() setting_sources=() env_values=()
  settings_defaults_load
  local -A azd_values=()
  local -a allowed=("${setting_names[@]}" AZURE_ENV_NAME AZURE_SUBSCRIPTION_ID AZURE_TENANT_ID AZURE_RESOURCE_GROUP
    AZETHEL_PENDING_RESOURCE_GROUP KEY_VAULT_NAME ENABLE_MANAGED_HTTPS GRANT_FOUNDRY_USER_ROLE PROVISION_BOOTSTRAP_ONLY PROVISION_POSTGRES POSTGRES_ADMIN_PASSWORD
    AKS_CLUSTER_ADMIN_PRINCIPAL_ID ETHELAPP_ADMIN_PASSWORD AKS_CLUSTER_NAME ACR_NAME ACR_LOGIN_SERVER
    STORAGE_ACCOUNT_NAME DOCUMENT_CONTAINER_NAME POSTGRES_SERVER_NAME POSTGRES_FQDN
    RUNTIME_IDENTITY_CLIENT_ID BOOTSTRAP_IDENTITY_CLIENT_ID AI_ACCOUNT_NAME
    AI_ACCOUNT_ENDPOINT AI_PROJECT_ID AI_PROJECT_NAME AI_EMBEDDING_DEPLOYMENT_NAME
    AI_INFERENCE_DEPLOYMENT_NAME)
  local -a environment_only=(AZURE_ENV_NAME AZURE_SUBSCRIPTION_ID AZURE_TENANT_ID AZURE_RESOURCE_GROUP
    AZETHEL_PENDING_RESOURCE_GROUP AKS_CLUSTER_NAME ACR_NAME ACR_LOGIN_SERVER
    STORAGE_ACCOUNT_NAME DOCUMENT_CONTAINER_NAME POSTGRES_SERVER_NAME POSTGRES_FQDN
    RUNTIME_IDENTITY_CLIENT_ID BOOTSTRAP_IDENTITY_CLIENT_ID AI_ACCOUNT_NAME
    AI_ACCOUNT_ENDPOINT AI_PROJECT_ID AI_PROJECT_NAME AI_EMBEDDING_DEPLOYMENT_NAME
    AI_INFERENCE_DEPLOYMENT_NAME ETHELAPP_ADMIN_PASSWORD)
  local key line raw decoded has_azd=false known environment=${1:-}
  SETTINGS_ERROR=''
  command -v azd >/dev/null 2>&1 && has_azd=true
  while IFS= read -r -d '' key && IFS= read -r -d '' raw; do
    if [[ "$has_azd" == true ]]; then
      local selected
      for selected in "${environment_only[@]}"; do
        [[ "$key" != "$selected" ]] || continue 2
      done
    fi
    env_values[$key]=$raw
  done < <(jq -jn --args 'env as $env | $ARGS.positional[] as $key |
    select($env | has($key)) | $key, "\u0000", $env[$key], "\u0000"' "${allowed[@]}")
  if [[ "$has_azd" == true && $# == 0 ]] && settings_environments_load; then
    environment=$(jq -r '.[] | select(.IsDefault) | .Name' "$work/environments.json")
  fi
  # With no selected environment, unqualified get-values can create one.
  if [[ -n "$environment" && -z "$SETTINGS_ERROR" ]]; then
    if RUN_TITLE='Reading selected azd settings' run_capture "$work/environment" 20 \
      azd --cwd "$root" env get-values --environment "$environment" --no-prompt; then
      while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" == *=* ]] || continue
        key=${line%%=*}
        known=false
        for raw in "${allowed[@]}"; do [[ "$raw" != "$key" ]] || known=true; done
        [[ "$known" == true ]] || continue
        # Match azd's parameter lookup for the admin override: saved value, then process.
        [[ ! ${env_values[$key]+present} || "$key" == AKS_CLUSTER_ADMIN_PRINCIPAL_ID ]] || continue
        raw=${line#*=}
        raw=${raw%$'\r'}
        if [[ "$raw" == \"* ]]; then
          if ! decoded=$(printf '%s\n' "$raw" | jq -er 'if type == "string" then . else error("expected string") end' 2>"$work/environment.err"); then
            SETTINGS_ERROR='The selected azd environment contains an invalid quoted value.'
            break
          fi
        elif [[ "$raw" == \'*\' ]]; then decoded=${raw:1:${#raw}-2}
        else decoded=$raw; fi
        azd_values[$key]=$decoded
      done <"$work/environment"
      if [[ -z "$SETTINGS_ERROR" && "${azd_values[AZURE_ENV_NAME]-}" != "$environment" ]]; then
        SETTINGS_ERROR='The azd environment name does not match the selected environment; inspect it with azd env get-values.'
      fi
      if [[ -z "$SETTINGS_ERROR" ]]; then
        for key in "${!azd_values[@]}"; do env_values[$key]=${azd_values[$key]}; done
      fi
    else SETTINGS_ERROR="Cannot read the selected azd environment: $RUN_ERROR"; fi
  fi
  for key in "${setting_names[@]}"; do
    settings[$key]=${setting_defaults[$key]}
    setting_sources[$key]=default
    if [[ -n "${env_values[$key]:-}" ]]; then
      settings[$key]=${env_values[$key]}
      setting_sources[$key]=environment
    fi
    if [[ ${overrides[$key]+present} ]]; then
      settings[$key]=${overrides[$key]}
      setting_sources[$key]=option
    fi
  done
}

settings_write() {
  local key
  : >"$work/settings.records"
  if [[ "$command_name" != refs ]]; then
    for key in "${setting_names[@]}"; do
      if [[ "$command_name" == estimate && "$key" != AZURE_LOCATION && "$key" != POSTGRES_SKU_NAME && "$key" != POSTGRES_SKU_TIER ]]; then continue; fi
      printf '%s\0%s\0%s\0' "$key" "${settings[$key]}" "${setting_sources[$key]}" >>"$work/settings.records"
    done
  fi
  jq -Rs 'split("\u0000")[:-1] | . as $v | [range(0; length; 3) | {name:$v[.],value:$v[.+1],source:$v[.+2]}]' \
    "$work/settings.records" >"$work/settings.json"
}

settings_check_cluster_admin_override() {
  local object_id=${env_values[AKS_CLUSTER_ADMIN_PRINCIPAL_ID]-}
  [[ -z "$object_id" || "$object_id" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]
}

settings_write_infrastructure_parameters() {
  local postgres=$1 destination=$2 enable_managed_https=${3:-false} grant_foundry_user_role=${4:-true}
  local principal_id
  principal_id=$(jq -er '.oid | strings | select(test("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"))' \
    "$work/preflight-az-principal.json") || return 1
  local pg_version=${settings[POSTGRES_VERSION]} sku=${settings[POSTGRES_SKU_NAME]} tier=${settings[POSTGRES_SKU_TIER]}
  if [[ "$postgres" == false ]]; then
    pg_version=${setting_defaults[POSTGRES_VERSION]}
    sku=${setting_defaults[POSTGRES_SKU_NAME]}
    tier=${setting_defaults[POSTGRES_SKU_TIER]}
  fi
  jq -n --arg name "${env_values[AZURE_ENV_NAME]}" \
    --arg location "${settings[AZURE_LOCATION]}" --arg aks "${settings[AKS_KUBERNETES_VERSION]}" \
    --arg principal_id "$principal_id" --arg admin_override "${env_values[AKS_CLUSTER_ADMIN_PRINCIPAL_ID]-}" \
    --arg enable_managed_https "$enable_managed_https" \
    --arg grant_foundry_user_role "$grant_foundry_user_role" \
    --arg ai_location "${settings[AZURE_AI_LOCATION]}" \
    --arg embedding_deployment "${settings[AZURE_AI_EMBEDDING_DEPLOYMENT_NAME]}" \
    --arg embedding_model "${settings[AZURE_AI_EMBEDDING_MODEL_NAME]}" \
    --arg embedding_version "${settings[AZURE_AI_EMBEDDING_MODEL_VERSION]}" \
    --arg embedding_sku "${settings[AZURE_AI_EMBEDDING_SKU_NAME]}" \
    --arg embedding_capacity "${settings[AZURE_AI_EMBEDDING_CAPACITY]}" \
    --arg inference_deployment "${settings[AZURE_AI_INFERENCE_DEPLOYMENT_NAME]}" \
    --arg inference_model "${settings[AZURE_AI_INFERENCE_MODEL_NAME]}" \
    --arg inference_version "${settings[AZURE_AI_INFERENCE_MODEL_VERSION]}" \
    --arg inference_sku "${settings[AZURE_AI_INFERENCE_SKU_NAME]}" \
    --arg inference_capacity "${settings[AZURE_AI_INFERENCE_CAPACITY]}" \
    --arg pg_version "$pg_version" --arg sku "$sku" --arg tier "$tier" --arg pg "$postgres" '
      { "$schema":"https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#",
        contentVersion:"1.0.0.0", parameters:({
          environmentName:$name, location:$location, aiLocation:$ai_location, kubernetesVersion:$aks, clusterAdminPrincipalId:$principal_id,
          clusterAdminPrincipalIdOverride:$admin_override,
          postgresVersion:$pg_version, postgresSkuName:$sku, postgresSkuTier:$tier,
          embeddingDeploymentName:$embedding_deployment, embeddingModelName:$embedding_model,
          embeddingModelVersion:$embedding_version, embeddingSkuName:$embedding_sku,
          embeddingCapacity:$embedding_capacity, inferenceDeploymentName:$inference_deployment,
          inferenceModelName:$inference_model, inferenceModelVersion:$inference_version,
          inferenceSkuName:$inference_sku, inferenceCapacity:$inference_capacity,
          enableManagedHttps:($enable_managed_https == "true"),
          grantFoundryUserRole:($grant_foundry_user_role == "true"),
          provisionBootstrapOnly:"false",
          provisionPostgres:$pg,
          postgresAdminPassword:(if $pg == "true" then "PreviewOnly123!NotARealPassword" else "" end)
        } | to_entries | map({key:.key,value:{value:
          (if .key == "embeddingCapacity" or .key == "inferenceCapacity" then (.value | tonumber) else .value end)}}) | from_entries) }' \
    >"$destination"
}
