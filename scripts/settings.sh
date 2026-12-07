#!/usr/bin/env bash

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

settings_load() {
  declare -gA settings=() setting_sources=() env_values=()
  settings_defaults_load
  local -A azd_values=()
  local -a allowed=("${setting_names[@]}" AZURE_ENV_NAME AZURE_SUBSCRIPTION_ID AZURE_TENANT_ID AZURE_RESOURCE_GROUP KEY_VAULT_NAME PROVISION_POSTGRES POSTGRES_ADMIN_PASSWORD)
  local key line raw decoded has_azd=false known
  SETTINGS_ERROR=''
  command -v azd >/dev/null 2>&1 && has_azd=true
  while IFS= read -r -d '' key && IFS= read -r -d '' raw; do
    if [[ "$has_azd" == true && ( "$key" == AZURE_ENV_NAME || "$key" == AZURE_SUBSCRIPTION_ID || "$key" == AZURE_TENANT_ID || "$key" == AZURE_RESOURCE_GROUP ) ]]; then continue; fi
    env_values[$key]=$raw
  done < <(jq -jn --args 'env as $env | $ARGS.positional[] as $key |
    select($env | has($key)) | $key, "\u0000", $env[$key], "\u0000"' "${allowed[@]}")
  if [[ "$has_azd" == true ]]; then
    if run_capture "$work/environment" 20 env AZD_NON_INTERACTIVE=true azd env get-values; then
      while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" == *=* ]] || continue
        key=${line%%=*}
        known=false
        for raw in "${allowed[@]}"; do [[ "$raw" != "$key" ]] || known=true; done
        [[ "$known" == true ]] || continue
        [[ ! ${env_values[$key]+present} ]] || continue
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

settings_write_infrastructure_parameters() {
  local postgres=$1 destination=$2
  local pg_version=${settings[POSTGRES_VERSION]} sku=${settings[POSTGRES_SKU_NAME]} tier=${settings[POSTGRES_SKU_TIER]}
  if [[ "$postgres" == false ]]; then
    pg_version=${setting_defaults[POSTGRES_VERSION]}
    sku=${setting_defaults[POSTGRES_SKU_NAME]}
    tier=${setting_defaults[POSTGRES_SKU_TIER]}
  fi
  jq -n --arg name "${env_values[AZURE_ENV_NAME]}" \
    --arg location "${settings[AZURE_LOCATION]}" --arg aks "${settings[AKS_KUBERNETES_VERSION]}" \
    --arg pg_version "$pg_version" --arg sku "$sku" --arg tier "$tier" --arg pg "$postgres" '
      { "$schema":"https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#",
        contentVersion:"1.0.0.0", parameters:({
          environmentName:$name, location:$location, kubernetesVersion:$aks,
          postgresVersion:$pg_version, postgresSkuName:$sku, postgresSkuTier:$tier,
          provisionPostgres:$pg,
          postgresAdminPassword:(if $pg == "true" then "PreviewOnly123!NotARealPassword" else "" end)
        } | map_values({value:.})) }' >"$destination"
}
