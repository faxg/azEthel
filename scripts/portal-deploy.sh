#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

portal_import_environment() {
  local key value
  az deployment group show --name "$FOUNDATION_DEPLOYMENT" --resource-group "$RESOURCE_GROUP" \
    --subscription "$SUBSCRIPTION_ID" --query properties.outputs --output json --only-show-errors >"$workspace/foundation.json"
  jq -e 'type == "object" and length > 0 and all(.[]; .type == "String" and (.value | type == "string"))' \
    "$workspace/foundation.json" >/dev/null
  azd --cwd "$checkout" env new "$ENVIRONMENT_NAME" --subscription "$SUBSCRIPTION_ID" \
    --location "$(az group show --name "$RESOURCE_GROUP" --subscription "$SUBSCRIPTION_ID" --query location -o tsv)" --no-prompt
  while IFS= read -r key; do
    value=$(jq -er --arg key "$key" '.[$key].value' "$workspace/foundation.json")
    azd --cwd "$checkout" env set "$key" "$value" --environment "$ENVIRONMENT_NAME" --no-prompt
  done < <(jq -r 'keys[]' "$workspace/foundation.json")
  azd --cwd "$checkout" env set AZURE_RESOURCE_GROUP "$RESOURCE_GROUP" --environment "$ENVIRONMENT_NAME" --no-prompt
  azd --cwd "$checkout" env set AZURE_TENANT_ID "$TENANT_ID" --environment "$ENVIRONMENT_NAME" --no-prompt
  vault=$(jq -er '.KEY_VAULT_NAME.value' "$workspace/foundation.json")
  cluster=$(jq -er '.AKS_CLUSTER_NAME.value' "$workspace/foundation.json")
  postgres=$(jq -er '.POSTGRES_SERVER_NAME.value' "$workspace/foundation.json")
  azd --cwd "$checkout" env set POSTGRES_ADMIN_PASSWORD \
    "akvs://$SUBSCRIPTION_ID/$vault/postgres-admin-password" --environment "$ENVIRONMENT_NAME" --no-prompt
  azd --cwd "$checkout" env set PROVISION_POSTGRES true --environment "$ENVIRONMENT_NAME" --no-prompt
}

portal_prepare_workloads() {
  local extensions routing
  extensions=$(az postgres flexible-server parameter show --name azure.extensions --server-name "$postgres" \
    --resource-group "$RESOURCE_GROUP" --subscription "$SUBSCRIPTION_ID" --query value --output tsv --only-show-errors)
  extensions=$(jq -nr --arg existing "$extensions" '
    ($existing | split(",") | map(gsub("^\\s+|\\s+$"; "") | ascii_downcase) | map(select(length > 0)))
    + ["uuid-ossp", "vector"] | unique | join(",")')
  az postgres flexible-server parameter set --name azure.extensions --value "$extensions" --server-name "$postgres" \
    --resource-group "$RESOURCE_GROUP" --subscription "$SUBSCRIPTION_ID" --output none --only-show-errors

  az extension add --name aks-preview --version 19.0.0b26 --allow-preview true --yes --only-show-errors
  routing=$(az aks show --name "$cluster" --resource-group "$RESOURCE_GROUP" --subscription "$SUBSCRIPTION_ID" \
    --query ingressProfile.webAppRouting.enabled --output tsv --only-show-errors)
  if [[ "$routing" == true ]]; then
    az aks approuting update --name "$cluster" --resource-group "$RESOURCE_GROUP" --subscription "$SUBSCRIPTION_ID" \
      --enable-default-domain --output none --only-show-errors
  elif [[ -z "$routing" || "$routing" == false ]]; then
    az aks approuting enable --name "$cluster" --resource-group "$RESOURCE_GROUP" --subscription "$SUBSCRIPTION_ID" \
      --enable-default-domain --nginx None --output none --only-show-errors
  else
    printf 'Unexpected application routing state: %s\n' "$routing" >&2
    return 1
  fi
  az aks update --name "$cluster" --resource-group "$RESOURCE_GROUP" --subscription "$SUBSCRIPTION_ID" \
    --enable-app-routing-istio --enable-gateway-api --output none --only-show-errors
}

portal_wait_access() {
  local deadline=$((SECONDS + 600)) ready crd
  az aks get-credentials --name "$cluster" --resource-group "$RESOURCE_GROUP" --subscription "$SUBSCRIPTION_ID" \
    --file "$workspace/kubeconfig" --format exec --overwrite-existing --only-show-errors
  export KUBECONFIG="$workspace/kubeconfig"
  kubelogin convert-kubeconfig --login azurecli --kubeconfig "$KUBECONFIG"
  while true; do
    ready=true
    if ! az keyvault secret list --vault-name "$vault" --subscription "$SUBSCRIPTION_ID" \
      --query '[].name' --output json --only-show-errors >"$workspace/secrets.json" 2>"$workspace/access.err"; then
      ready=false
    elif ! kubectl --request-timeout=30s get gatewayclass approuting-istio -o json >"$workspace/gatewayclass.json" 2>"$workspace/access.err"; then
      ready=false
    elif ! jq -e 'any(.status.conditions[]?; .type == "Accepted" and .status == "True")' "$workspace/gatewayclass.json" >/dev/null; then
      ready=false
    else
      for crd in gateways.gateway.networking.k8s.io httproutes.gateway.networking.k8s.io defaultdomaincertificates.approuting.kubernetes.azure.com; do
        if ! kubectl --request-timeout=30s get crd "$crd" -o json >"$workspace/crd.json" 2>"$workspace/access.err" ||
          ! jq -e 'any(.status.conditions[]?; .type == "Established" and .status == "True")' "$workspace/crd.json" >/dev/null; then
          ready=false
          break
        fi
      done
    fi
    [[ "$ready" != true ]] || return 0
    if (( SECONDS >= deadline )); then
      printf '%s\n' 'Timed out waiting for Key Vault/AKS permissions and managed Gateway CRDs.' >&2
      cat "$workspace/access.err" >&2
      return 1
    fi
    printf '%s\n' 'Waiting for Key Vault/AKS permissions and managed Gateway CRDs.' >&2
    sleep 15
  done
}

portal_write_outputs() {
  local url status group
  kubectl --namespace ethel get configmap azethel-release -o json >"$workspace/release.json"
  url=$(jq -er '.data.url | select(test("^https://ethel\\.[a-f0-9]{24}\\.[a-z0-9]+\\.aksapp\\.io$"))' "$workspace/release.json")
  status=$(curl --fail --silent --show-error --proto '=https' --max-time 30 --output /dev/null \
    --write-out '%{http_code}' "$url/readyz")
  [[ "$status" == 200 ]] || { printf 'Expected HTTP 200 from App readiness, got %s.\n' "$status" >&2; return 1; }
  group=$(printf '%s' "$RESOURCE_GROUP" | jq -sRr @uri)
  jq -n --arg url "$url" --arg passwordUrl "https://portal.azure.com/#@$TENANT_ID/resource/subscriptions/$SUBSCRIPTION_ID/resourceGroups/$group/providers/Microsoft.KeyVault/vaults/$vault/secrets" \
    '{appUrl:$url, adminUsername:"ethelapp_admin", adminPasswordUrl:$passwordUrl}' >"$AZ_SCRIPTS_OUTPUT_PATH"
}

portal_main() {
  : "${SUBSCRIPTION_ID:?}" "${TENANT_ID:?}" "${RESOURCE_GROUP:?}" "${ENVIRONMENT_NAME:?}"
  : "${SOURCE_REVISION:?}" "${RUNNER_CLIENT_ID:?}" "${FOUNDATION_DEPLOYMENT:?}"
  : "${AZD_VERSION:?}" "${KUBECTL_VERSION:?}" "${AZ_SCRIPTS_OUTPUT_PATH:?}"
  [[ "$SOURCE_REVISION" =~ ^[a-f0-9]{40}$ ]] || { printf '%s\n' 'A full source commit is required.' >&2; return 2; }

  workspace=$(mktemp -d)
  checkout="$workspace/source"
  trap 'rm -rf -- "$workspace"' EXIT
  stage='installing deployment tools'
  trap 'printf "Portal rollout failed while %s. Inspect Azure deployment operations and the ethel release lock before retrying. No rollback was attempted.\n" "$stage" >&2' ERR
  export AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no AZURE_DEV_COLLECT_TELEMETRY=no
  tdnf install -y git gettext tar gzip openssl coreutils ca-certificates
  mkdir "$workspace/bin" "$checkout"
  curl --fail --silent --show-error --location \
    "https://azuresdkartifacts.z5.web.core.windows.net/azd/standalone/release/$AZD_VERSION/azd-linux-amd64.tar.gz" \
    --output "$workspace/azd.tar.gz"
  tar -xzf "$workspace/azd.tar.gz" -C "$workspace/bin"
  mv "$workspace/bin/azd-linux-amd64" "$workspace/bin/azd"
  chmod 700 "$workspace/bin/azd"
  export PATH="$workspace/bin:$PATH"
  az aks install-cli --client-version "v$KUBECTL_VERSION" --kubelogin-version v0.2.22 \
    --install-location "$workspace/bin/kubectl" --kubelogin-install-location "$workspace/bin/kubelogin" --only-show-errors
  stage='fetching the immutable azEthel source'
  git -C "$checkout" init --quiet
  git -C "$checkout" remote add origin https://github.com/faxg/azEthel.git
  git -C "$checkout" fetch --quiet --depth=1 origin "$SOURCE_REVISION"
  git -C "$checkout" checkout --quiet --detach FETCH_HEAD
  [[ "$(git -C "$checkout" rev-parse HEAD)" == "$SOURCE_REVISION" ]]

  stage='importing the provisioned target into private azd state'
  az account set --subscription "$SUBSCRIPTION_ID"
  azd auth login --managed-identity --client-id "$RUNNER_CLIENT_ID" --no-prompt
  portal_import_environment
  stage='preparing PostgreSQL extensions and managed HTTPS'
  portal_prepare_workloads
  portal_wait_access
  stage='checking and releasing the pinned workloads'
  bash "$checkout/azethel" deploy --check --no-progress --no-color
  bash "$checkout/azethel" deploy --yes --no-progress --no-color
  stage='reading the verified release URL'
  portal_write_outputs
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  portal_main "$@"
fi
