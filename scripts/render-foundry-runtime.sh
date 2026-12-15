#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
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
AZURE_DEV_USER_AGENT=microsoft_foundry_skill azd --cwd "$root" env get-values \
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

required=(
  AZURE_TENANT_ID AI_ACCOUNT_ENDPOINT AI_EMBEDDING_DEPLOYMENT_NAME
  AI_INFERENCE_DEPLOYMENT_NAME RUNTIME_IDENTITY_CLIENT_ID KEY_VAULT_NAME
)
for key in "${required[@]}"; do
  [[ -n "${values[$key]:-}" ]] || {
    printf 'The selected azd environment is missing %s; provision Foundry before rendering.\n' "$key" >&2
    exit 1
  }
done

[[ "${values[AZURE_TENANT_ID]}" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]] || {
  printf 'AZURE_TENANT_ID is not a valid Entra tenant ID; no Kubernetes resources were rendered.\n' >&2
  exit 1
}
[[ "${values[RUNTIME_IDENTITY_CLIENT_ID]}" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]] || {
  printf 'RUNTIME_IDENTITY_CLIENT_ID is not a valid Entra client ID; no Kubernetes resources were rendered.\n' >&2
  exit 1
}
[[ "${values[AI_ACCOUNT_ENDPOINT]}" =~ ^https://[A-Za-z0-9.-]+\.openai\.azure\.com/$ ]] || {
  printf 'AI_ACCOUNT_ENDPOINT is not a valid Azure OpenAI account endpoint; no Kubernetes resources were rendered.\n' >&2
  exit 1
}
for key in AI_EMBEDDING_DEPLOYMENT_NAME AI_INFERENCE_DEPLOYMENT_NAME; do
  [[ "${values[$key]}" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,63}$ ]] || {
    printf '%s is not a valid deployment alias; no Kubernetes resources were rendered.\n' "$key" >&2
    exit 1
  }
done
[[ "${values[KEY_VAULT_NAME]}" =~ ^[A-Za-z][A-Za-z0-9-]{1,22}[A-Za-z0-9]$ ]] || {
  printf 'KEY_VAULT_NAME is invalid; no Kubernetes resources were rendered.\n' >&2
  exit 1
}

for key in "${required[@]}"; do
  printf -v "$key" '%s' "${values[$key]}"
  export "$key"
done
envsubst '${AZURE_TENANT_ID} ${AI_ACCOUNT_ENDPOINT} ${AI_EMBEDDING_DEPLOYMENT_NAME} ${AI_INFERENCE_DEPLOYMENT_NAME} ${RUNTIME_IDENTITY_CLIENT_ID} ${KEY_VAULT_NAME}' \
  <"$root/k8s/templates/foundry-runtime.yaml.in"
