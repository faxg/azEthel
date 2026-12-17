#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/foundry-runtime.sh
source "$root/scripts/foundry-runtime.sh"
environment=${1:-}
if [[ ! "$environment" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,62}$ ]]; then
  printf 'Usage: %s <azd-environment>\n' "${0##*/}" >&2
  exit 2
fi

for tool in azd envsubst jq; do
  command -v "$tool" >/dev/null 2>&1 || {
    printf 'Install %s and ensure it is on PATH.\n' "$tool" >&2
    exit 127
  }
done

work=$(mktemp -d "${TMPDIR:-/tmp}/azethel-foundry-render.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
set +e
azd --cwd "$root" env get-values \
  --environment "$environment" --no-prompt |
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" == *=* ]] || continue
    key=${line%%=*}
    case "$key" in
      AZURE_TENANT_ID|AI_ACCOUNT_ENDPOINT|AI_EMBEDDING_DEPLOYMENT_NAME|AI_INFERENCE_DEPLOYMENT_NAME|RUNTIME_IDENTITY_CLIENT_ID|KEY_VAULT_NAME)
        printf '%s\n' "$line" >>"$work/selected"
        ;;
    esac
  done
azd_status=${PIPESTATUS[0]}
set -e
if [[ "$azd_status" != 0 ]]; then
  printf 'Cannot read azd environment %s; no Kubernetes resources were rendered.\n' "$environment" >&2
  exit 1
fi

declare -A values=()
while IFS= read -r line || [[ -n "$line" ]]; do
  key=${line%%=*}
  value=${line#*=}
  value=${value%$'\r'}
  if [[ "$value" == \"* ]]; then
    value=$(printf '%s\n' "$value" | jq -er 'if type == "string" then . else error("expected string") end') || {
      printf 'Invalid %s in azd environment %s; no Kubernetes resources were rendered.\n' "$key" "$environment" >&2
      exit 1
    }
  elif [[ "$value" == \'*\' ]]; then
    value=${value:1:${#value}-2}
  fi
  [[ ! ${values[$key]+present} ]] || {
    printf 'Duplicate %s in azd environment %s; no Kubernetes resources were rendered.\n' "$key" "$environment" >&2
    exit 1
  }
  values[$key]=$value
done <"$work/selected"

foundry_runtime_render "${values[AZURE_TENANT_ID]-}" "${values[AI_ACCOUNT_ENDPOINT]-}" \
  "${values[AI_EMBEDDING_DEPLOYMENT_NAME]-}" "${values[AI_INFERENCE_DEPLOYMENT_NAME]-}" \
  "${values[RUNTIME_IDENTITY_CLIENT_ID]-}" "${values[KEY_VAULT_NAME]-}" || {
  printf '%s No Kubernetes resources were rendered.\n' "$FOUNDRY_RUNTIME_ERROR" >&2
  exit 1
}
