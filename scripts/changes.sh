#!/usr/bin/env bash
# Records managed CLI mutations and what-if predictions to private JSONL logs
# under .azure/changes/ without logging secret values or raw passthrough calls.

changes_classify() {
  change_action='' change_scope=azure
  if [[ "${1:-}" == env ]]; then
    shift
    while [[ "${1:-}" == *=* ]]; do shift; done
  fi
  local tool=${1:-}
  (( $# == 0 )) || shift
  if [[ "${1:-}" == --cwd ]]; then shift 2; fi
  case "$tool:${1:-}:${2:-}" in
    az:group:create) change_action='Create or update resource group' ;;
    az:group:delete) change_action='Delete resource group and its resources' ;;
    az:provider:register) change_action='Register resource provider' ;;
    az:role:assignment) [[ "${3:-}" != create ]] || change_action='Grant vault-scoped role' ;;
    az:keyvault:set-policy) change_action='Update vault secret access policy' ;;
    az:keyvault:secret) [[ "${3:-}" != set ]] || change_action='Store Key Vault secret (value omitted)' ;;
    az:keyvault:purge) change_action='Permanently purge deleted vault' ;;
    az:cognitiveservices:account) [[ "${3:-}" != purge ]] || change_action='Permanently purge deleted Cognitive Services/Foundry account' ;;
    az:account:set) change_action='Select Azure CLI subscription'; change_scope=local ;;
    azd:provision:*) change_action='Apply Bicep infrastructure through azd' ;;
    azd:env:set) change_action='Update azd environment settings (values omitted)'; change_scope=local ;;
    azd:env:new) change_action='Create local azd environment'; change_scope=local ;;
    azd:env:select) change_action='Select local azd environment'; change_scope=local ;;
  esac
  [[ -n "$change_action" ]] || return 0
  local previous='' argument target=''
  if [[ "$tool:${1:-}:${2:-}" == azd:env:set ]]; then
    target=${3%%=*}
    [[ "$target" =~ ^[A-Z][A-Z0-9_]*$ ]] || target=''
  else
    for argument in "$@"; do
      case "$previous" in
        --name|--vault-name|--namespace|--scope|--subscription)
          if [[ "$argument" =~ ^[a-zA-Z0-9/._-]+$ ]]; then target+=" $previous=$argument"; fi ;;
      esac
      previous=$argument
    done
  fi
  [[ -z "$target" ]] || change_action+=" ($target)"
}

changes_record() {
  local state=$1 action=$2 scope=$3 resource=${4:-}
  if [[ -z "${changes_file:-}" ]]; then
    local directory="${root:-$PWD}/.azure/changes"
    mkdir -p -- "$directory" || die 1 'Cannot create the change record; no further managed changes will be attempted.'
    changes_file=$(mktemp "$directory/run-XXXXXXXX.jsonl") || die 1 'Cannot open the change record.'
    chmod 600 "$changes_file"
  fi
  jq -nc --arg state "$state" --arg action "$action" --arg scope "$scope" --arg resource "$resource" \
    --arg command "${command_name:-setup}" --arg subscription "${env_values[AZURE_SUBSCRIPTION_ID]:-}" \
    --arg group "${env_values[AZURE_RESOURCE_GROUP]:-}" \
    '{time:(now | todateiso8601),command:$command,state:$state,action:$action,scope:$scope,
      subscription:$subscription,resource_group:$group,resource:$resource}' >>"$changes_file" ||
    die 1 'Cannot write the change record; no further managed changes will be attempted.'
}

changes_begin() {
  changes_classify "$@"
  changes_pending=$change_action changes_scope=$change_scope
  [[ -z "$changes_pending" ]] || changes_record attempted "$changes_pending" "$changes_scope"
}

changes_end() {
  local status=$1
  if [[ -n "${changes_pending:-}" ]]; then
    if [[ "$status" == 0 ]]; then
      changes_record succeeded "$changes_pending" "$changes_scope"
    else
      changes_record uncertain "$changes_pending; tool exited $status, partial changes may remain" "$changes_scope"
    fi
    changes_pending=''
  fi
}

changes_predictions() {
  local response=$1
  shift
  [[ " $* " == *' deployment group what-if '* ]] || return 0
  local resource action
  while IFS=$'\t' read -r resource action; do
    [[ -n "$resource" ]] || continue
    changes_record planned "$action (what-if prediction, not an actual change)" azure "$resource"
  done < <(jq -r '.changes[]? | select(.changeType == "Create" or .changeType == "Modify" or .changeType == "Delete") |
    select(.resourceId | type == "string") | [.resourceId,.changeType] | @tsv' "$response" 2>/dev/null)
}

changes_finish() {
  local status=$1
  if [[ -n "${changes_pending:-}" ]]; then
    changes_end interrupted
    [[ "${verbose:-false}" == true ]] || printf 'Warning: an interrupted operation may have left partial changes.\n' >&2
  fi
  [[ -n "${changes_file:-}" ]] || return 0
  if [[ "${verbose:-false}" != true ]]; then
    [[ "$status" == 0 ]] || printf 'Change record: %s\n' "$changes_file" >&2
    return 0
  fi
  printf '\nWhat changed (managed operations):\n' >&2
  jq -rs 'map(select(.state != "attempted")) | unique_by([.scope,.action,.state,.resource])[] |
    "  \(.state): \(.action) [\(.scope)]\(if .resource == "" then "" else " " + .resource end)"' "$changes_file" >&2
  printf 'Change record: %s\nSucceeded means the tool returned success, not necessarily a change. Observed resources are verified state, not a before/after diff. Raw az/azd and external operations are not tracked.\n' "$changes_file" >&2
}
