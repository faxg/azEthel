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
  printf 'Locations saved.\n'
  if [[ "$verbose" == true ]]; then printf 'AI deployment is not implemented.\n'; fi
)

ui_azure_subscription() {
  local selected=${1:-} tenant=${2:-}
  local -a choices
  if ! RUN_TITLE='Discovering Azure subscriptions' run_capture "$work/subscriptions.json" 90 \
    az account list --refresh --output json --only-show-errors; then
    printf 'Error: cannot discover subscriptions: %s Sign in to Azure CLI (az) first; azd login is separate.\n' "$RUN_ERROR" >&2
    return 1
  fi
  if ! jq -es -L "$root/scripts/filters" '
    include "checks";
    length == 1 and (.[0] | type == "array" and all(.[];
      (.id | _guid) and (.tenantId | _guid) and (.name | type == "string") and
      (.state | type == "string")) and
    ([.[] | select(.state == "Enabled")] | length > 0 and
      (group_by(.id | ascii_downcase) | all(.[]; length == 1))))
    ' "$work/subscriptions.json" >/dev/null 2>&1; then
    printf 'Error: no unambiguous enabled subscriptions were returned. Sign in to Azure CLI with the intended tenant and retry.\n' >&2
    return 1
  fi
  if [[ -z "$selected" ]]; then
    mapfile -t choices < <(jq -r --arg saved "$tenant" --arg sub "${AZURE_SUBSCRIPTION_ID:-}" \
      --arg tenant "${AZURE_TENANT_ID:-}" '
      map(select(.state == "Enabled" and ($saved == "" or
        (.tenantId | ascii_downcase) == ($saved | ascii_downcase)))) |
      sort_by([(.id | ascii_downcase) != ($sub | ascii_downcase),
        (.tenantId | ascii_downcase) != ($tenant | ascii_downcase)])[] |
      "\(.name | gsub("[[:cntrl:]]"; " ")) | \(.id) | tenant \(.tenantId)\t\(.id)"' "$work/subscriptions.json")
    (( ${#choices[@]} > 0 )) || die 2 "No enabled subscriptions match the saved tenant. Review sign-in or use Select Azure targets."
    if ! selected=$(ui_prompt choose --header 'Select the deployment subscription and tenant' \
      --label-delimiter $'\t' -- "${choices[@]}" $'Back\tback'); then return 130; fi
    [[ "$selected" != back ]] || return 130
  fi
  if ! jq -er --arg id "$selected" --arg tenant "$tenant" '
    .[] | select(.state == "Enabled" and (.id | ascii_downcase) == ($id | ascii_downcase) and
      ($tenant == "" or (.tenantId | ascii_downcase) == ($tenant | ascii_downcase))) |
    [.id, .tenantId] | @tsv' "$work/subscriptions.json"; then
    printf 'Error: the subscription was not available in the expected tenant. Review sign-in or use Select Azure targets.\n' >&2
    return 1
  fi
}

ui_azure_group_name_valid() {
  [[ ${#1} -le 90 && "$1" =~ ^[A-Za-z0-9_().\ -]+$ && "$1" != *. ]]
}

ui_azure_group_selection() {
  local subscription=$1 mode=$2 selection group
  local -a choices
  if ! RUN_TITLE='Discovering existing resource groups' run_capture "$work/groups.json" 60 \
    az group list --subscription "$subscription" --output json --only-show-errors; then
    printf 'Error: cannot list resource groups: %s No targets were changed.\n' "$RUN_ERROR" >&2
    return 1
  fi
  if ! jq -es 'length == 1 and (.[0] | type == "array" and
    all(.[]; .name | type == "string" and length > 0 and (test("[[:cntrl:]]") | not)) and
    (group_by(.name | ascii_downcase) | all(.[]; length == 1)))' "$work/groups.json" >/dev/null 2>&1; then
    printf 'Error: invalid or ambiguous resource group list. No targets were changed.\n' >&2
    return 1
  fi
  mapfile -t choices < <(jq -r --arg name "${AZURE_RESOURCE_GROUP:-}" '
    sort_by((.name | ascii_downcase) != ($name | ascii_downcase))[] |
    "\(.name)\tgroup:\(.name)"' "$work/groups.json")
  if [[ "$mode" == menu ]]; then
    choices=($'Create a new resource group\tnew' "${choices[@]}")
  elif (( ${#choices[@]} == 0 )); then
    die 2 "No existing resource groups were found. To intentionally create one, run ./azethel create-or-use <resource-group> separately."
  fi
  if ! selection=$(ui_prompt choose --header 'Select a resource group' \
    --label-delimiter $'\t' -- "${choices[@]}" $'Back\tback'); then return 130; fi
  case "$selection" in
    back) return 130 ;;
    new)
      [[ "$mode" == menu ]] || die 2 "This command requires an existing resource group."
      if ! group=$(ui_prompt input --header 'New resource group name' --value rg-azethel); then return 130; fi
      if ! ui_azure_group_name_valid "$group" ||
        jq -e --arg name "$group" 'any(.[]; (.name | ascii_downcase) == ($name | ascii_downcase))' "$work/groups.json" >/dev/null; then
        printf 'Error: choose a valid, unused resource group name (up to 90 characters, not ending in a period). No resources or targets were changed.\n' >&2
        return 1
      fi
      printf 'new:%s\n' "$group"
      ;;
    group:*)
      group=${selection#group:}
      if ! jq -e --arg name "$group" 'any(.[]; .name == $name)' "$work/groups.json" >/dev/null; then
        printf 'Error: the selected resource group was not in the discovered list.\n' >&2
        return 1
      fi
      printf '%s\n' "$selection"
      ;;
    *) printf 'Error: invalid resource group selection. No targets were changed.\n' >&2; return 1 ;;
  esac
}

ui_azure_environment_selection() {
  local selection environment suggested=${AZURE_ENV_NAME:-dev}
  local -a choices
  [[ "$suggested" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,19}$ ]] || suggested=dev
  mapfile -t choices < <(jq -r --arg name "$suggested" '
    sort_by(.Name != $name)[] | "\(.Name)\tenvironment:\(.Name)"' "$work/environments.json")
  if ! selection=$(ui_prompt choose --header 'Select the azd environment to configure' --label-delimiter $'\t' \
    -- "${choices[@]}" $'Create a new environment\tnew' $'Back\tback'); then return 130; fi
  case "$selection" in
    back) return 130 ;;
    new)
      if ! environment=$(ui_prompt input --header 'New environment name (letters, digits, hyphens; max 20)' \
        --value "$suggested"); then return 130; fi
      if [[ ! "$environment" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,19}$ ]] ||
        jq -e --arg name "$environment" 'any(.[]; .Name == $name)' "$work/environments.json" >/dev/null; then
        printf 'Error: choose a valid, unused environment name. No targets were changed.\n' >&2
        return 1
      fi
      selection="new:$environment"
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
  printf '%s\n' "$selection"
}

ui_azure_targets() {
  local mode=${1:-menu} requested=${2:-} tool subscription tenant group group_region='' environment='' selection
  local create=false create_group=false saved_subscription='' saved_tenant='' saved_group='' preferred_region
  for tool in jq timeout az azd; do require "$tool"; done
  [[ -n "${work:-}" ]] || runtime_init
  if [[ "$mode" == menu ]]; then
    declare -gA env_values=()
    settings_defaults_load
    preferred_region=${AZURE_LOCATION:-${setting_defaults[AZURE_LOCATION]}}
  else
    environment=${env_values[AZURE_ENV_NAME]:-}
    if [[ "$mode" == named && "$yes" == true ]]; then
      [[ -n "$environment" && -n "${env_values[AZURE_SUBSCRIPTION_ID]:-}" ]] ||
        die 2 "With --yes, select an azd environment with a saved subscription first. Run create-or-use interactively or use Select Azure targets."
    fi
    if [[ -z "$environment" ]]; then
      selection=$(ui_azure_environment_selection) || return
      environment=${selection#*:}
      if [[ "$selection" == new:* ]]; then
        create=true
      else
        settings_load "$environment"
        [[ -z "$SETTINGS_ERROR" ]] || die 1 "$SETTINGS_ERROR"
      fi
    fi
    saved_subscription=${env_values[AZURE_SUBSCRIPTION_ID]:-}
    saved_tenant=${env_values[AZURE_TENANT_ID]:-}
    saved_group=${env_values[AZURE_RESOURCE_GROUP]:-}
    preferred_region=${AZURE_LOCATION:-${setting_defaults[AZURE_LOCATION]}}
    if [[ "$mode" == named ]]; then preferred_region=${settings[AZURE_LOCATION]}; fi
  fi
  selection=$(ui_azure_subscription "$saved_subscription" "$saved_tenant") || return
  IFS=$'\t' read -r subscription tenant <<<"$selection"
  if [[ "$mode" == named || -n "$saved_group" ]]; then
    group=${requested:-$saved_group}
    ui_azure_group_name_valid "$group" || die 2 "Invalid resource group name. No targets were changed."
    if ! RUN_TITLE="Checking resource group $group" run_capture "$work/group-exists.json" 60 \
      az group exists --name="$group" --subscription "$subscription" --output json --only-show-errors; then
      die 1 "Could not check resource group $group: $RUN_ERROR No targets were changed."
    fi
    create_group=$(jq -ers 'if . == [true] then "false" elif . == [false] then "true" else empty end' "$work/group-exists.json") ||
      die 1 "Azure did not confirm whether $group exists. No targets were changed."
    if [[ "$create_group" == true && "$mode" != named ]]; then
      die 2 "The saved resource group $group does not exist. Use Select Azure targets to select an existing group."
    fi
  else
    selection=$(ui_azure_group_selection "$subscription" "$mode") || return
    group=${selection#*:}
    if [[ "$selection" == new:* ]]; then create_group=true; fi
  fi
  if [[ "$mode" != menu ]] &&
    [[ "$create_group" == true || "${saved_group,,}" != "${group,,}" || "${saved_subscription,,}" != "${subscription,,}" ]] &&
    [[ -n "${env_values[KEY_VAULT_NAME]:-}" || -n "${env_values[POSTGRES_ADMIN_PASSWORD]:-}" ]]; then
    die 2 "The selected azd environment has existing Key Vault deployment state. Select a fresh azd environment before targeting $group."
  fi
  if [[ "$create_group" == true ]]; then
    if [[ "$mode" == named && ( "$yes" == true || ${overrides[AZURE_LOCATION]+present} ) ]]; then
      group_region=$preferred_region
      [[ "$group_region" =~ ^[a-z0-9]+$ ]] && grep -Fxq -- "$group_region" "$root/config/eu-data-boundary-regions.txt" ||
        die 2 "Select a permitted EU resource group region with --location. No targets were changed."
    else
      group_region=$(ui_choose_region 'Resource group region (EU policy)' "$preferred_region") || return
      [[ "$group_region" != Back ]] || return 130
    fi
  fi
  if [[ "$mode" == menu ]]; then
    settings_environments_load || die 1 "$SETTINGS_ERROR"
    selection=$(ui_azure_environment_selection) || return
    environment=${selection#*:}
    if [[ "$selection" == new:* ]]; then create=true; fi
  fi
  if [[ "$mode" != named || "$yes" != true || "$verbose" == true ]]; then
    printf 'Subscription: %s\nTenant: %s\nResource group: %s\nazd environment: %s\n' \
      "$subscription" "$tenant" "$group" "$environment"
    if [[ "$create_group" == true ]]; then printf 'New resource group location: %s\n' "$group_region"; fi
  fi
  local confirmation='Save these azd targets and make this the active Azure CLI subscription? Existing targets will be replaced; no Azure resources will be created.'
  if [[ "$create_group" == true ]]; then
    confirmation='Create this Azure resource group and save these azd targets? Existing targets will be replaced. No other resources will be created.'
  fi
  if [[ "$mode" != named || "$yes" != true ]] && ! ui_prompt confirm "$confirmation"; then
    printf 'Cancelled. No targets were changed.\n'
    return 130
  fi
  env_values[AZURE_SUBSCRIPTION_ID]=$subscription
  env_values[AZURE_RESOURCE_GROUP]=$group
  if [[ "$create_group" == true ]]; then
    ui_azure_command az group create --name "$group" --location "$group_region" \
      --subscription "$subscription" --output none --only-show-errors || return
    if [[ "$verbose" == true ]]; then
      printf 'Resource group created or already present: %s. It will not be deleted if later setup fails.\n' "$group"
    fi
  fi
  if [[ "$create" == true ]]; then
    ui_azure_command azd --cwd "$root" env new "$environment" --subscription "$subscription" \
      --location "${group_region:-$preferred_region}" --no-prompt || return
  fi
  ui_azure_command az account set --subscription "$subscription" || return
  ui_azure_command azd --cwd "$root" env set "AZURE_SUBSCRIPTION_ID=$subscription" \
    "AZURE_TENANT_ID=$tenant" "AZURE_RESOURCE_GROUP=$group" --environment "$environment" --no-prompt || return
  ui_azure_command azd --cwd "$root" env select "$environment" --no-prompt || return
  if [[ "$mode" != menu ]]; then
    settings_load "$environment"
    [[ -z "$SETTINGS_ERROR" ]] || die 1 "$SETTINGS_ERROR"
    [[ "${env_values[AZURE_SUBSCRIPTION_ID]:-}" == "$subscription" &&
      "${env_values[AZURE_TENANT_ID]:-}" == "$tenant" && "${env_values[AZURE_RESOURCE_GROUP]:-}" == "$group" ]] ||
      die 1 "The saved azd targets do not match the confirmed targets. Inspect the selected environment before continuing."
  fi
  if [[ "$mode" == named ]]; then
    local action=reused
    if [[ "$create_group" == true ]]; then action="created in $group_region"; fi
    printf 'Azure targets saved: %s (%s; azd: %s).\n' "$group" "$action" "$environment"
  else
    printf 'Azure targets saved.\n'
  fi
}
