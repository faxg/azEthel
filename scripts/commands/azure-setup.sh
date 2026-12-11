#!/usr/bin/env bash
# Shared CLI state is supplied by the dispatcher.
# shellcheck disable=SC2154

ui_azure_command() {
  local status
  if [[ -n "${AZETHEL_TUI_SOCKET:-}" ]]; then
    printf 'AZETHEL_PROGRESS\tRunning %s\n' "$1" >&2
  fi
  changes_begin "$@"
  if "$root/azethel" "$@"; then status=0; else status=$?; fi
  changes_end "$status"
  [[ "$status" != 0 ]] || return 0
  printf 'Error: %s exited with code %s. Setup may be partial; review the tool output and retry.\n' "$1" "$status" >&2
  return "$status"
}

ui_azure_login() {
  local tool=$1 method=$2 tenant=$3 status
  local -a args=()
  if [[ "$tool" == az ]]; then args=(login); else args=(auth login); fi
  [[ "$method" != 'Device code' ]] || args+=(--use-device-code)
  if [[ -n "$tenant" ]]; then
    if [[ "$tool" == az ]]; then args+=(--tenant "$tenant"); else args+=(--tenant-id "$tenant"); fi
  fi
  printf 'Starting %s sign-in. Follow the tool prompts; do not share device codes.\n' "$tool"
  if "$root/azethel" "$tool" "${args[@]}"; then
    printf '%s sign-in completed.\n' "$tool"
  else
    status=$?
    printf 'Error: %s sign-in exited with code %s; review the tool output before retrying.\n' "$tool" "$status" >&2
    return "$status"
  fi
}

ui_choose_region() {
  local title=$1 preferred=$2 line selected found=false
  local -a regions=()
  if [[ ! -r "$root/config/eu-data-boundary-regions.txt" ]]; then
    printf 'Error: cannot read the EU region policy.\n' >&2
    return 1
  fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    [[ -n "$line" && "$line" != \#* ]] || continue
    if [[ ! "$line" =~ ^[a-z0-9]+$ ]]; then
      printf 'Error: the EU region policy contains an invalid entry.\n' >&2
      return 1
    fi
    regions+=("$line")
    [[ "$line" != "$preferred" ]] || found=true
  done <"$root/config/eu-data-boundary-regions.txt"
  if (( ${#regions[@]} == 0 )); then
    printf 'Error: the EU region policy has no regions.\n' >&2
    return 1
  fi
  if [[ "$found" != true ]]; then
    printf 'The suggested region is not in the EU policy; select an allowed region.\n' >&2
    preferred=${regions[0]}
  fi
  if ! selected=$(ui_prompt choose --header "$title" --selected "$preferred" -- "${regions[@]}" Back); then return 130; fi
  if [[ "$selected" != Back ]]; then
    found=false
    for line in "${regions[@]}"; do [[ "$line" != "$selected" ]] || found=true; done
    if [[ "$found" != true ]]; then
      printf 'Error: the selected region is not in the EU policy.\n' >&2
      return 1
    fi
  fi
  printf '%s\n' "$selected"
}

ui_azure_locations() (
  local app ai
  for tool in jq timeout azd; do require "$tool"; done
  [[ -n "${work:-}" ]] || runtime_init
  cd "$root"
  # shellcheck source=scripts/settings.sh
  source "$root/scripts/settings.sh"
  settings_load
  if [[ -n "$SETTINGS_ERROR" ]]; then
    printf 'Error: cannot read the selected azd environment; inspect it with azd env get-values before retrying.\n' >&2
    return 1
  fi
  if [[ -z ${env_values[AZURE_ENV_NAME]:-} ]]; then
    printf 'Error: select or create an azd environment first using Select Azure targets.\n' >&2
    return 1
  fi
  if ! app=$(ui_choose_region 'Application region (EU policy)' "${settings[AZURE_LOCATION]}"); then return 1; fi
  [[ "$app" != Back ]] || return 130
  if ! ai=$(ui_choose_region 'AI region (EU policy; future configuration)' "${settings[AZURE_AI_LOCATION]}"); then return 1; fi
  [[ "$ai" != Back ]] || return 130
  printf 'azd environment: %s\nApplication region: %s\nAI region: %s\n' "${env_values[AZURE_ENV_NAME]}" "$app" "$ai"
  if ! ui_prompt confirm 'Save these regions in the selected azd environment? No Azure resources will be changed.'; then
    printf 'Cancelled. No locations were changed.\n'
    return 130
  fi
  ui_azure_command azd --cwd "$root" env set "AZURE_LOCATION=$app" "AZURE_AI_LOCATION=$ai" \
    --environment "${env_values[AZURE_ENV_NAME]}" --no-prompt || return
  printf 'Locations saved. Run Check readiness to verify regional support; AI deployment is not implemented.\n'
)

ui_azure_targets() {
  local tool subscription tenant group group_region='' environment selection create=false create_group=false
  local -a choices=()
  for tool in jq timeout az azd; do require "$tool"; done
  [[ -n "${work:-}" ]] || runtime_init
  # shellcheck source=scripts/settings.sh
  source "$root/scripts/settings.sh"
  settings_defaults_load
  if ! RUN_TITLE='Discovering Azure subscriptions' run_capture "$work/subscriptions.json" 90 \
    az account list --refresh --output json --only-show-errors; then
    printf 'Error: cannot discover subscriptions: %s Sign in to Azure CLI (az) first; azd login is separate.\n' "$RUN_ERROR" >&2
    return 1
  fi
  if ! jq -e -L "$root/scripts/filters" '
    include "checks";
    type == "array" and all(.[];
      (.id | _guid) and (.tenantId | _guid) and (.name | type == "string") and
      (.state | type == "string")) and
    ([.[] | select(.state == "Enabled")] | length > 0 and
      (group_by(.id | ascii_downcase) | all(.[]; length == 1)))
    ' "$work/subscriptions.json" >/dev/null 2>&1; then
    printf 'Error: no unambiguous enabled subscriptions were returned. Sign in to Azure CLI with the intended tenant and retry.\n' >&2
    return 1
  fi
  mapfile -t choices < <(jq -r '.[] | select(.state == "Enabled") |
    "\(.name | gsub("[[:cntrl:]]"; " ")) | \(.id) | tenant \(.tenantId)\t\(.id)"' "$work/subscriptions.json")
  if ! subscription=$(ui_prompt choose --header 'Select the deployment subscription and tenant' \
    --label-delimiter $'\t' -- "${choices[@]}" $'Back\tback'); then return 130; fi
  [[ "$subscription" != back ]] || return 130
  if ! tenant=$(jq -er --arg id "$subscription" '
    .[] | select(.state == "Enabled" and .id == $id) | .tenantId' "$work/subscriptions.json"); then
    printf 'Error: the selected subscription was not in the discovered list.\n' >&2
    return 1
  fi
  if ! RUN_TITLE='Discovering existing resource groups' run_capture "$work/groups.json" 60 \
    az group list --subscription "$subscription" --output json --only-show-errors; then
    printf 'Error: cannot list resource groups: %s No targets were changed.\n' "$RUN_ERROR" >&2
    return 1
  fi
  if ! jq -e 'type == "array" and
    all(.[]; .name | type == "string" and length > 0 and (test("[[:cntrl:]]") | not)) and
    (group_by(.name | ascii_downcase) | all(.[]; length == 1))' "$work/groups.json" >/dev/null 2>&1; then
    printf 'Error: invalid or ambiguous resource group list. No targets were changed.\n' >&2
    return 1
  fi
  mapfile -t choices < <(jq -r '.[] | "\(.name)\tgroup:\(.name)"' "$work/groups.json")
  if ! selection=$(ui_prompt choose --header 'Select a resource group or create one' \
    --label-delimiter $'\t' -- $'Create a new resource group\tnew' "${choices[@]}" $'Back\tback'); then return 130; fi
  case "$selection" in
    back) return 130 ;;
    new)
      create_group=true
      if ! group=$(ui_prompt input --header 'New resource group name' --value rg-azethel); then return 130; fi
      if [[ ${#group} -gt 90 || ! "$group" =~ ^[A-Za-z0-9_().\ -]+$ || "$group" == *. ]] ||
        jq -e --arg name "$group" 'any(.[]; (.name | ascii_downcase) == ($name | ascii_downcase))' "$work/groups.json" >/dev/null; then
        printf 'Error: choose a valid, unused resource group name (up to 90 characters, not ending in a period). No resources or targets were changed.\n' >&2
        return 1
      fi
      if ! group_region=$(ui_choose_region 'Resource group region (EU policy)' "${AZURE_LOCATION:-${setting_defaults[AZURE_LOCATION]}}"); then return 1; fi
      [[ "$group_region" != Back ]] || return 130
      ;;
    group:*)
      group=${selection#group:}
      if ! jq -e --arg name "$group" 'any(.[]; .name == $name)' "$work/groups.json" >/dev/null; then
        printf 'Error: the selected resource group was not in the discovered list.\n' >&2
        return 1
      fi
      ;;
    *) printf 'Error: invalid resource group selection. No targets were changed.\n' >&2; return 1 ;;
  esac
  if ! RUN_TITLE='Reading azd environments' run_capture "$work/environments.json" 30 \
    azd --cwd "$root" env list --output json --no-prompt; then
    printf 'Error: cannot list azd environments: %s No targets were changed.\n' "$RUN_ERROR" >&2
    return 1
  fi
  if ! jq -e 'type == "array" and
    all(.[]; .Name | type == "string" and length > 0 and (test("[[:cntrl:]]") | not)) and
    (group_by(.Name) | all(.[]; length == 1))' "$work/environments.json" >/dev/null 2>&1; then
    printf 'Error: invalid or ambiguous azd environments; use azd env list to inspect them. No targets were changed.\n' >&2
    return 1
  fi
  mapfile -t choices < <(jq -r '.[] | "\(.Name)\tenvironment:\(.Name)"' "$work/environments.json")
  if ! selection=$(ui_prompt choose --header 'Select the azd environment to configure' --label-delimiter $'\t' \
    -- "${choices[@]}" $'Create a new environment\tnew' $'Back\tback'); then return 130; fi
  case "$selection" in
    back) return 130 ;;
    new)
      create=true
      if ! environment=$(ui_prompt input --header 'New environment name (letters, digits, hyphens; max 20)' --value dev); then return 130; fi
      if [[ ! "$environment" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,19}$ ]] ||
        jq -e --arg name "$environment" 'any(.[]; .Name == $name)' "$work/environments.json" >/dev/null; then
        printf 'Error: choose a valid, unused environment name. No targets were changed.\n' >&2
        return 1
      fi
      ;;
    environment:*)
      environment=${selection#environment:}
      if ! jq -e --arg name "$environment" 'any(.[]; .Name == $name)' "$work/environments.json" >/dev/null; then
        printf 'Error: the selected environment was not in the discovered list.\n' >&2
        return 1
      fi
      ;;
    *) printf 'Error: invalid environment selection. No targets were changed.\n' >&2; return 1 ;;
  esac
  if [[ ! "$environment" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,19}$ ]]; then
    printf 'Error: this deployment needs an environment name of at most 20 letters, digits or hyphens. No targets were changed.\n' >&2
    return 1
  fi
  printf 'Subscription: %s\nTenant: %s\nResource group: %s\nazd environment: %s\n' \
    "$subscription" "$tenant" "$group" "$environment"
  local confirmation='Save these azd targets and make this the active Azure CLI subscription? Existing targets will be replaced; no Azure resources will be created.'
  if [[ "$create_group" == true ]]; then
    printf 'New resource group location: %s\n' "$group_region"
    confirmation='Create this Azure resource group and save these azd targets? Existing targets will be replaced. No other resources will be created.'
  fi
  if ! ui_prompt confirm "$confirmation"; then
    printf 'Cancelled. No targets were changed.\n'
    return 130
  fi
  if [[ "$create_group" == true ]]; then
    ui_azure_command az group create --name "$group" --location "$group_region" \
      --subscription "$subscription" --output none --only-show-errors || return
    printf 'Resource group created or already present: %s. It will not be deleted if later setup fails.\n' "$group"
  fi
  if [[ "$create" == true ]]; then
    ui_azure_command azd --cwd "$root" env new "$environment" --subscription "$subscription" \
      --location "${group_region:-${AZURE_LOCATION:-${setting_defaults[AZURE_LOCATION]}}}" --no-prompt || return
  fi
  ui_azure_command az account set --subscription "$subscription" || return
  ui_azure_command azd --cwd "$root" env set "AZURE_SUBSCRIPTION_ID=$subscription" \
    "AZURE_TENANT_ID=$tenant" "AZURE_RESOURCE_GROUP=$group" --environment "$environment" --no-prompt || return
  ui_azure_command azd --cwd "$root" env select "$environment" --no-prompt || return
  printf 'Azure targets saved. Native logins are reused across CLI sessions; run Check readiness to verify both deployment identities and prerequisites.\n'
}
