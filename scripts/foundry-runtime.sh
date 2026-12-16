#!/usr/bin/env bash

foundry_runtime_value_valid() {
  local key=$1 value=$2
  case "$key" in
    AZURE_TENANT_ID|RUNTIME_IDENTITY_CLIENT_ID)
      [[ "$value" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]] ;;
    AI_ACCOUNT_ENDPOINT)
      [[ "$value" =~ ^https://[A-Za-z0-9.-]+\.openai\.azure\.com/$ ]] ;;
    AI_EMBEDDING_DEPLOYMENT_NAME|AI_INFERENCE_DEPLOYMENT_NAME)
      [[ "$value" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,63}$ ]] ;;
    KEY_VAULT_NAME)
      [[ "$value" =~ ^[A-Za-z][A-Za-z0-9-]{1,22}[A-Za-z0-9]$ ]] ;;
    *) return 2 ;;
  esac
}

foundry_runtime_validate_value() {
  local key=$1 value=$2 description
  if [[ -z "$value" ]]; then
    FOUNDRY_RUNTIME_ERROR="The selected azd environment is missing $key; provision Foundry before rendering."
    return 1
  fi
  if foundry_runtime_value_valid "$key" "$value"; then return 0; fi
  case "$key" in
    AZURE_TENANT_ID) description='a valid Entra tenant ID' ;;
    RUNTIME_IDENTITY_CLIENT_ID) description='a valid Entra client ID' ;;
    AI_ACCOUNT_ENDPOINT) description='a valid Azure OpenAI account endpoint' ;;
    AI_EMBEDDING_DEPLOYMENT_NAME|AI_INFERENCE_DEPLOYMENT_NAME) description='a valid deployment alias' ;;
    KEY_VAULT_NAME) description='a valid Key Vault name' ;;
  esac
  FOUNDRY_RUNTIME_ERROR="$key is not $description."
  return 1
}

foundry_runtime_render() {
  local key value index
  local -a keys=(
    AZURE_TENANT_ID AI_ACCOUNT_ENDPOINT AI_EMBEDDING_DEPLOYMENT_NAME
    AI_INFERENCE_DEPLOYMENT_NAME RUNTIME_IDENTITY_CLIENT_ID KEY_VAULT_NAME
  )
  local -a values=("$1" "$2" "$3" "$4" "$5" "$6")
  for index in "${!keys[@]}"; do
    key=${keys[$index]}
    value=${values[$index]}
    if [[ -z "$value" ]]; then
      FOUNDRY_RUNTIME_ERROR="The selected azd environment is missing $key; provision Foundry before rendering."
      return 1
    fi
  done
  for index in "${!keys[@]}"; do
    key=${keys[$index]}
    value=${values[$index]}
    foundry_runtime_validate_value "$key" "$value" || return 1
  done
  AZURE_TENANT_ID=${values[0]} AI_ACCOUNT_ENDPOINT=${values[1]} \
    AI_EMBEDDING_DEPLOYMENT_NAME=${values[2]} AI_INFERENCE_DEPLOYMENT_NAME=${values[3]} \
    RUNTIME_IDENTITY_CLIENT_ID=${values[4]} KEY_VAULT_NAME=${values[5]} \
    envsubst '${AZURE_TENANT_ID} ${AI_ACCOUNT_ENDPOINT} ${AI_EMBEDDING_DEPLOYMENT_NAME} ${AI_INFERENCE_DEPLOYMENT_NAME} ${RUNTIME_IDENTITY_CLIENT_ID} ${KEY_VAULT_NAME}' \
    <"$root/k8s/templates/foundry-runtime.yaml.in"
}
