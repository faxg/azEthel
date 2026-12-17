#!/usr/bin/env bash
set -Eeuo pipefail

[[ "${DEPLOYMENT_CONSENT:-}" == 'I agree' ]] || {
  printf '%s\n' 'Explicit consent to costs, public HTTPS and subscription preview registration is required.' >&2
  exit 2
}
[[ "${ENVIRONMENT_NAME:-}" =~ ^[a-z][a-z0-9-]{0,19}$ ]] || {
  printf '%s\n' 'Environment name must start with a lowercase letter and contain only lowercase letters, digits and hyphens (at most 20 characters).' >&2
  exit 2
}
: "${SUBSCRIPTION_ID:?}"

stage='registering Azure prerequisites'
trap 'printf "Portal prerequisite failure while %s. Inspect deployment-script logs; no rollback was attempted.\n" "$stage" >&2' ERR
az account set --subscription "$SUBSCRIPTION_ID"

access_error=$(mktemp)
trap 'rm -f -- "$access_error"' EXIT
deadline=$((SECONDS + 600))
until az provider show --namespace Microsoft.ContainerService --subscription "$SUBSCRIPTION_ID" \
  --query namespace --output tsv --only-show-errors >/dev/null 2>"$access_error"; do
  if ! grep -Eq 'AuthorizationFailed|Forbidden' "$access_error" || (( SECONDS >= deadline )); then
    cat "$access_error" >&2
    printf '%s\n' 'Cannot verify subscription registration access for the Portal identity.' >&2
    exit 1
  fi
  printf '%s\n' 'Waiting for the subscription registration role to propagate.' >&2
  sleep 15
done

# Include the foundation providers and the deployment-script container provider.
providers=(
  Microsoft.Authorization Microsoft.Compute Microsoft.ContainerRegistry
  Microsoft.ContainerService Microsoft.CognitiveServices Microsoft.DBforPostgreSQL
  Microsoft.Insights Microsoft.KeyVault Microsoft.ManagedIdentity Microsoft.Network
  Microsoft.OperationalInsights Microsoft.PolicyInsights Microsoft.Storage
  Microsoft.ContainerInstance
)
for provider in "${providers[@]}"; do
  state=$(az provider show --namespace "$provider" --subscription "$SUBSCRIPTION_ID" \
    --query registrationState --output tsv --only-show-errors)
  case "$state" in
    Registered) ;;
    Registering|NotRegistered|Unregistered)
      az provider register --namespace "$provider" --subscription "$SUBSCRIPTION_ID" --wait --output none --only-show-errors ;;
    *)
      printf 'Unexpected registration state for %s: %s\n' "$provider" "$state" >&2
      exit 1 ;;
  esac
done

stage='registering the subscription-wide AKS managed-domain preview'
az feature register --namespace Microsoft.ContainerService --name DefaultDomainPreview \
  --subscription "$SUBSCRIPTION_ID" --output none --only-show-errors
deadline=$((SECONDS + 1800))
while true; do
  state=$(az feature show --namespace Microsoft.ContainerService --name DefaultDomainPreview \
    --subscription "$SUBSCRIPTION_ID" --query properties.state --output tsv --only-show-errors)
  case "$state" in
    Registered) break ;;
    Registering|Pending)
      (( SECONDS < deadline )) || {
        printf '%s\n' 'Timed out waiting for DefaultDomainPreview registration. Inspect the subscription feature before retrying.' >&2
        exit 1
      }
      sleep 15 ;;
    *)
      printf 'Unexpected DefaultDomainPreview registration state: %s\n' "$state" >&2
      exit 1 ;;
  esac
done
az provider register --namespace Microsoft.ContainerService --subscription "$SUBSCRIPTION_ID" \
  --wait --output none --only-show-errors
printf '%s\n' 'Azure providers and managed-domain preview are registered.'
