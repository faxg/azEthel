#!/usr/bin/env bash
# Shared CLI state is supplied by the dispatcher.
# shellcheck disable=SC2154

ui_azure_command() {
  local status
  if "$root/azethel" "$@"; then return 0; else status=$?; fi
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

ui_azure_targets() {
  local tool subscription tenant group environment selection create=false
  local -a choices=()
  for tool in jq timeout az azd; do require "$tool"; done
  [[ -n "${work:-}" ]] || runtime_init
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
  if ! subscription=$(gum choose --header 'Select the deployment subscription and tenant' \
    --label-delimiter $'\t' -- "${choices[@]}" $'Back\tback'); then return 130; fi
  [[ "$subscription" != back ]] || return 0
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
  if ! jq -e 'type == "array" and length > 0 and
    all(.[]; .name | type == "string" and length > 0 and (test("[[:cntrl:]]") | not)) and
    (group_by(.name | ascii_downcase) | all(.[]; length == 1))' "$work/groups.json" >/dev/null 2>&1; then
    printf 'Error: no valid existing resource groups were returned. Create a resource group in the selected subscription or select another subscription, then retry. No targets were changed.\n' >&2
    return 1
  fi
  mapfile -t choices < <(jq -r '.[] | "\(.name)\tgroup:\(.name)"' "$work/groups.json")
  if ! group=$(gum choose --header 'Select an existing resource group (no resources will be created)' \
    --label-delimiter $'\t' -- "${choices[@]}" $'Back\tback'); then return 130; fi
  [[ "$group" != back ]] || return 0
  group=${group#group:}
  if ! jq -e --arg name "$group" 'any(.[]; .name == $name)' "$work/groups.json" >/dev/null; then
    printf 'Error: the selected resource group was not in the discovered list.\n' >&2
    return 1
  fi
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
  if ! selection=$(gum choose --header 'Select the azd environment to configure' --label-delimiter $'\t' \
    -- "${choices[@]}" $'Create a new environment\tnew' $'Back\tback'); then return 130; fi
  case "$selection" in
    back) return 0 ;;
    new)
      create=true
      if ! environment=$(gum input --header 'New environment name (letters, digits, hyphens; max 20)' --value dev); then return 130; fi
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
  if ! gum confirm 'Save these azd targets and make this the active Azure CLI subscription? Existing targets will be replaced; no Azure resources will be created.'; then
    printf 'Cancelled. No targets were changed.\n'
    return 0
  fi
  if [[ "$create" == true ]]; then
    ui_azure_command azd --cwd "$root" env new "$environment" --subscription "$subscription" \
      --location "${AZURE_LOCATION:-westeurope}" --no-prompt || return
  fi
  ui_azure_command az account set --subscription "$subscription" || return
  ui_azure_command azd --cwd "$root" env set "AZURE_SUBSCRIPTION_ID=$subscription" \
    "AZURE_TENANT_ID=$tenant" "AZURE_RESOURCE_GROUP=$group" --environment "$environment" --no-prompt || return
  ui_azure_command azd --cwd "$root" env select "$environment" --no-prompt || return
  printf 'Azure targets saved. Native logins are reused across CLI sessions; run Check readiness to verify both deployment identities and prerequisites.\n'
}
