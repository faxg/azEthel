#!/usr/bin/env bash
# Shared CLI state is supplied by the dispatcher; single-quoted expressions are jq programs.
# shellcheck disable=SC2016,SC2154

# These filters emit only fixed descriptions and validated numeric quantities,
# never tool output, IDs, secret values or command arguments.
diagnose_checks() {
  preflight_eval_checks report_add "$@"
}

diagnose_azure_query() {
  local name=$1 expression=$2
  local RUN_TITLE="Checking $1"
  shift 2
  if run_capture "$work/diagnose-azure.json" 90 \
    env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no AZURE_CORE_COLLECT_TELEMETRY=no \
    az "$@" --output json --only-show-errors; then
    diagnose_checks "$name" "$expression" "$work/diagnose-azure.json"
  else
    report_add "$name" UNKNOWN "The read-only Azure query failed or timed out; inspect Azure CLI directly."
  fi
}

diagnose_has_blockers() {
  local name status detail
  while IFS= read -r -d '' name && IFS= read -r -d '' status && IFS= read -r -d '' detail; do
    [[ $status == PASS ]] || return 0
  done <"$work/checks.records"
  return 1
}

diagnose_identity() {
  if preflight_identity "$1" "$2"; then
    report_add "deployment identity" "$PREFLIGHT_STATUS" "$PREFLIGHT_DETAIL"
  else
    report_add "deployment identity" "$PREFLIGHT_STATUS" "$PREFLIGHT_DETAIL"
    return 1
  fi
}

diagnose_managed_domain_feature() {
  local subscription=$1 state detail state_valid=false
  managed_https_preview_enabled=false
  managed_https_preview_exact=false
  if run_capture "$work/diagnose-managed-domain.json" 60 \
    env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no AZURE_CORE_COLLECT_TELEMETRY=no \
    az feature show --namespace Microsoft.ContainerService --name DefaultDomainPreview \
    --subscription "$subscription" --output json --only-show-errors &&
    state=$(jq -er '.properties.state | strings | select(length > 0)' \
      "$work/diagnose-managed-domain.json" 2>/dev/null); then
    state_valid=true
    case "$state" in
      Registered)
        managed_https_preview_enabled=true
        managed_https_preview_exact=true
        detail='The managed-domain preview feature is registered.' ;;
      NotRegistered|Unregistered)
        detail='DefaultDomainPreview is not registered. What-if omits managed HTTPS; provision can register it after confirmation and validate the enabled template before deployment.' ;;
      Registering|Pending|Unregistering)
        detail='DefaultDomainPreview registration is incomplete. What-if omits managed HTTPS; provision waits for registration and validates the enabled template before deployment.' ;;
      Failed)
        detail='DefaultDomainPreview registration failed. What-if omits managed HTTPS; provision can retry registration after confirmation and validate the enabled template before deployment.' ;;
      *)
        detail='DefaultDomainPreview state is not recognized. What-if omits managed HTTPS; inspect the feature state before relying on this preview.' ;;
    esac
  else
    detail='DefaultDomainPreview state could not be read. What-if omits managed HTTPS; inspect the feature state before relying on this preview.'
  fi
  if [[ "$managed_domain" == true ]]; then
    if [[ "$state_valid" == true ]]; then
      diagnose_checks "managed domain feature" managed_domain_check "$work/diagnose-managed-domain.json"
    else
      report_add "managed domain feature" UNKNOWN "Feature registration state is unavailable; no registration was changed."
    fi
    diagnose_azure_query "aks-preview extension" aks_preview_check extension list
  fi
  managed_https_preview_detail=$detail
}

diagnose_preview() {
  local subscription=$1 group=$2 postgres=true
  local RUN_TITLE='Previewing infrastructure changes'
  if ! settings_check_cluster_admin_override; then
    report_add "deployment preview" FAIL "AKS_CLUSTER_ADMIN_PRINCIPAL_ID must be an Entra object ID (UUID), or empty to use the deployment identity."
    return
  fi
  [[ "$skip_postgres" != true ]] || postgres=false
  settings_write_infrastructure_parameters "$postgres" "$work/preview-parameters.json" \
    "$managed_https_preview_enabled" true ||
    die 1 "Cannot prepare infrastructure what-if parameters."
  if ! run_capture "$work/preview.json" 180 env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no \
    AZURE_CORE_COLLECT_TELEMETRY=no az deployment group what-if \
    --resource-group "$group" --subscription "$subscription" --template-file "$work/diagnose-template.txt" \
    --parameters "@$work/preview-parameters.json" --validation-level Provider \
    --no-pretty-print --no-prompt true --output json --only-show-errors; then
    if grep -Eiq 'AuthorizationFailed|Forbidden|LinkedAuthorizationFailed' "$work/command.err"; then
      report_add "deployment preview" FAIL "Azure denied the what-if request; verify deployment and role-assignment permissions for the selected resource group."
    elif grep -Eiq 'ResourceGroupNotFound|ResourceGroupNotFoundForSubscription' "$work/command.err"; then
      report_add "deployment preview" FAIL "The selected resource group does not exist in the selected subscription."
    else
      report_add "deployment preview" UNKNOWN "Azure what-if failed or timed out; inspect the deployment preview directly. No resources were changed."
    fi
  elif jq -e 'type == "object" and (.changes | type == "array") and
    any(.changes[]; .changeType == "Delete")' "$work/preview.json" >/dev/null 2>&1; then
    report_add "deployment preview" FAIL "Azure what-if reports a resource deletion; review the planned changes before provisioning."
  elif ! jq -e 'type == "object" and (.error == null) and (.status == null or .status == "Succeeded") and (.changes | type == "array") and
    all(.changes[]; (.changeType | type == "string") and .changeType != "Ignore" and .changeType != "Unsupported")' \
    "$work/preview.json" >/dev/null 2>&1; then
    report_add "deployment preview" UNKNOWN "Azure what-if returned incomplete, ignored or unsupported changes; deployment permissions and resources were not fully verified."
  elif [[ "$managed_https_preview_exact" != true ]]; then
    report_add "deployment preview" UNKNOWN "$managed_https_preview_detail No resources were changed."
  else
    report_add "deployment preview" PASS "Azure what-if accepted the selected infrastructure; secret access and live capacity remain unverified."
  fi
}

diagnose_regions() {
  local region=${settings[AZURE_LOCATION]} ai_region=${settings[AZURE_AI_LOCATION]}
  if ! settings_load_eu_regions; then
    report_add regions FAIL "The checked-in EU region policy cannot be read."
    return
  fi
  if [[ -z $region ]]; then
    report_add "application region" UNKNOWN "Select a region explicitly."
  elif settings_region_allowed "$region"; then
    report_add "application region" PASS "The selected region is in the EU policy; service availability is not established."
    diagnose_location=$region
  else
    report_add "application region" FAIL "The selected region is not in the checked-in EU policy."
  fi
  if [[ -z $ai_region ]]; then
    report_add "AI region" UNKNOWN "Select an AI region explicitly."
  elif settings_region_allowed "$ai_region"; then
    report_add "AI region" PASS "The selected AI region is in the EU policy; model availability and processing residency are not established."
  else
    report_add "AI region" FAIL "The selected AI region is not in the checked-in EU policy."
  fi
}

diagnose_live() {
  local subscription=""
  if [[ -n ${SETTINGS_ERROR:-} ]]; then
    report_add "Azure context" UNKNOWN "Context alignment cannot be verified until the selected azd environment can be read completely."
    report_add "azd subscription target" UNKNOWN "The selected azd environment is incomplete; partially parsed targets are not used."
    report_add "azd tenant target" UNKNOWN "The selected azd environment is incomplete; partially parsed targets are not used."
    report_add "Azure prerequisite scope" UNKNOWN "Target-dependent Azure checks were skipped because the selected azd environment could not be read completely."
    return
  fi
  if [[ -z ${env_values[AZURE_ENV_NAME]:-} ]]; then
    report_add "azd environment" FAIL "Select or create an azd environment before running preflight."
    return
  fi
  if ! run_capture "$work/diagnose-azd-auth.json" 30 env AZD_NON_INTERACTIVE=true \
    azd auth login --check-status --no-prompt --output json ||
    ! jq -e '.status == "success"' "$work/diagnose-azd-auth.json" >/dev/null 2>&1; then
    report_add "azd authentication" FAIL "azd is not signed in or its authentication could not be verified."
    return
  fi
  report_add "azd authentication" PASS "azd authentication is available; access to the selected target is checked separately."
  if run_capture "$work/diagnose-context.json" 90 \
    env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no AZURE_CORE_COLLECT_TELEMETRY=no \
    az account show --output json --only-show-errors; then
    if ! jq -rs -L "$root/scripts/filters" \
      --arg subscription "${env_values[AZURE_SUBSCRIPTION_ID]-}" \
      --arg tenant "${env_values[AZURE_TENANT_ID]-}" \
      'include "checks"; (if length == 1 then .[0] else null end) | azure_context($subscription; $tenant) |
       .subscription, (.checks[] | [.name, .status, .detail] | @tsv)' \
      "$work/diagnose-context.json" >"$work/diagnose-context.tsv" 2>/dev/null; then
      diagnose_checks "Azure context" 'azure_context($subscription; $tenant).checks[]' -n \
        --arg subscription "${env_values[AZURE_SUBSCRIPTION_ID]-}" \
        --arg tenant "${env_values[AZURE_TENANT_ID]-}"
    else
      local name status detail
      {
        IFS= read -r subscription
        while IFS=$'\t' read -r name status detail; do
          report_add "$name" "$status" "$detail"
        done
      } <"$work/diagnose-context.tsv"
    fi
  else
    report_add "Azure context" UNKNOWN "Cannot inspect the active Azure context; no authentication or context changes were attempted."
    diagnose_checks "azd targets" \
      'azure_context($subscription; $tenant).checks[] | select(.name != "Azure context")' -n \
      --arg subscription "${env_values[AZURE_SUBSCRIPTION_ID]-}" \
      --arg tenant "${env_values[AZURE_TENANT_ID]-}"
  fi
  if [[ -z $subscription ]]; then
    report_add "Azure prerequisite scope" UNKNOWN "Subscription-scoped checks require an enabled context and matching selected azd subscription and tenant targets."
    return
  fi
  diagnose_identity "$subscription" "${env_values[AZURE_TENANT_ID]}" || return

  diagnose_azure_query "Microsoft.PolicyInsights" \
    'provider_checks | select(.name == "Microsoft.PolicyInsights")' \
    provider list --subscription "$subscription"

  diagnose_managed_domain_feature "$subscription"
  if [[ -z $diagnose_location ]]; then
    report_add "Azure regional prerequisites" UNKNOWN "Select a permitted application region before querying regional availability."
    return
  fi

  diagnose_node_prerequisites "$subscription" "$diagnose_location"
  if [[ $skip_postgres != true ]] && run_capture "$work/diagnose-postgres.json" 90 \
    env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no AZURE_CORE_COLLECT_TELEMETRY=no \
    az postgres flexible-server list-skus --location "$diagnose_location" --subscription "$subscription" --output json --only-show-errors; then
    diagnose_checks "PostgreSQL regional SKU" 'postgres_sku_check($sku; $tier)' \
      --arg sku "${settings[POSTGRES_SKU_NAME]}" --arg tier "${settings[POSTGRES_SKU_TIER]}" "$work/diagnose-postgres.json"
  elif [[ $skip_postgres != true ]]; then
    report_add "PostgreSQL regional SKU" UNKNOWN "The PostgreSQL SKU query failed or timed out."
  fi
  if [[ -z ${env_values[AZURE_RESOURCE_GROUP]:-} ]]; then
    report_add "resource group" FAIL "Subscription checks completed. Select an existing resource group for the dry-run preview, or use provision --create-resource-group to create one after confirmation."
  else
    diagnose_preview "$subscription" "${env_values[AZURE_RESOURCE_GROUP]}"
  fi
}

diagnose_node_prerequisites() {
  local name status detail
  preflight_node_prerequisites "$1" "$2"
  while IFS= read -r -d '' name && IFS= read -r -d '' status && IFS= read -r -d '' detail; do
    report_add "$name" "$status" "$detail"
  done <"$work/preflight-checks.records"
}

command_diagnose() {
  local tool missing=false bicep=false
  local diagnose_location=""
  local managed_https_preview_enabled=false managed_https_preview_exact=false managed_https_preview_detail=''
  local RUN_TITLE='Checking local prerequisites'
  local -A available=()
  if [[ -n ${SETTINGS_ERROR:-} ]]; then
    report_add "azd environment" UNKNOWN "Cannot fully read the selected azd environment; inspect its configuration directly."
  fi
  local -a required=(git az azd kubectl kubelogin cmp)
  if [[ $skip_postgres != true && -z ${env_values[POSTGRES_ADMIN_PASSWORD]:-} ]]; then required+=(openssl tr); fi
  for tool in "${required[@]}"; do
    if command -v "$tool" >/dev/null 2>&1; then
      available[$tool]=true
      report_add "$tool" PASS "Available on PATH."
    else
      available[$tool]=false
      report_add "$tool" FAIL "Install the required tool and ensure it is on PATH."
    fi
  done
  if [[ ${available[git]} == true ]]; then
    if run_capture "$work/diagnose-version.txt" 20 git --version && [[ -s $work/diagnose-version.txt ]]; then
      report_add "Git version" PASS "Git responds to its version command."
    else report_add "Git version" FAIL "Git did not respond to its version command."; fi
  fi
  if [[ ${available[openssl]-} == true ]]; then
    if run_capture "$work/diagnose-version.txt" 20 openssl version && [[ -s $work/diagnose-version.txt ]]; then
      report_add "OpenSSL version" PASS "OpenSSL responds to its version command."
    else report_add "OpenSSL version" FAIL "OpenSSL did not respond to its version command."; fi
  fi
  if [[ ${available[azd]} == true ]]; then
    if run_capture "$work/diagnose-version.txt" 20 azd version && [[ -s $work/diagnose-version.txt ]]; then
      report_add "azd version" PASS "The installed tool responds to its version command."
    else
      report_add "azd version" FAIL "The version command failed, timed out or returned no version."
    fi
  fi
  if [[ ${available[kubelogin]} == true ]]; then
    if run_capture "$work/diagnose-version.txt" 20 kubelogin --version && [[ -s $work/diagnose-version.txt ]]; then
      report_add "kubelogin version" PASS "The installed tool responds to its version command."
    else
      report_add "kubelogin version" FAIL "The version command failed, timed out or returned no version."
    fi
  fi
  if [[ ${available[az]} == true ]]; then
    if run_capture "$work/diagnose-version.json" 20 env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no \
      AZURE_CORE_COLLECT_TELEMETRY=no az version --output json; then
      diagnose_checks "Azure CLI version" azure_cli_version_check "$work/diagnose-version.json"
    else
      report_add "Azure CLI version" FAIL "The version command failed or timed out; Azure CLI 2.86.0 or later is required."
    fi
    if run_capture "$work/diagnose-bicep-version.txt" 30 env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no \
      AZURE_CORE_COLLECT_TELEMETRY=no az bicep version && [[ -s $work/diagnose-bicep-version.txt ]]; then
      bicep=true
      report_add "Bicep CLI" PASS "The installed Bicep CLI responds; no installation was attempted."
    else
      report_add "Bicep CLI" FAIL "An installed Bicep CLI is required; no installation was attempted."
    fi
  fi
  for tool in azure.yaml infra/main.bicep infra/main.parameters.json k8s/base/kustomization.yaml; do
    [[ -f $root/$tool && -r $root/$tool ]] || missing=true
  done
  if [[ $missing == false ]]; then
    report_add project PASS "Required deployment files are present."
  else
    report_add project FAIL "One or more required deployment files are missing or unreadable."
  fi
  diagnose_regions
  # Pass the potential secret via process substitution so it never enters jq argv.
  # PROVISION_POSTGRES is internal (controlled via --skip-postgres), so phase is
  # fixed to "true" here and AI mode/compatibility are filtered out of diagnose.
  diagnose_checks configuration \
    '{aks: $aks, pg_version: $pg_version, pg_sku: $pg_sku, pg_tier: $pg_tier, ai_mode: $ai_mode, phase: "true", secret: $secret} |
     configuration_checks | select(.name != "AI model compatibility" and .name != "AI mode") |
     select($skip != "true" or (.name | startswith("PostgreSQL") | not) or .name == "PostgreSQL administrator secret")' -n \
    --arg aks "${settings[AKS_KUBERNETES_VERSION]}" \
    --arg pg_version "${settings[POSTGRES_VERSION]}" \
    --arg pg_sku "${settings[POSTGRES_SKU_NAME]}" --arg pg_tier "${settings[POSTGRES_SKU_TIER]}" \
    --arg ai_mode "${settings[AZURE_AI_MODE]}" \
    --arg skip "$skip_postgres" \
    --rawfile secret <(printf '%s' "${env_values[POSTGRES_ADMIN_PASSWORD]-}")
  if [[ $bicep == true ]]; then
    if run_capture "$work/diagnose-template.txt" 60 env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no \
      AZURE_CORE_COLLECT_TELEMETRY=no az bicep build --file "$root/infra/main.bicep" --stdout \
      && [[ -s $work/diagnose-template.txt ]]; then
      report_add "Bicep template" PASS "The main template and referenced modules compile; no deployment was attempted."
    else
      report_add "Bicep template" FAIL "The main template did not compile or returned no output."
    fi
  else
    report_add "Bicep template" UNKNOWN "Compilation requires an installed, working Azure and Bicep CLI."
  fi
  local -a render=()
  if command -v kustomize >/dev/null 2>&1; then
    render=(kustomize build)
  elif [[ ${available[kubectl]} == true ]]; then
    render=(kubectl kustomize)
  fi
  if [[ -z ${render[0]-} ]]; then
    report_add Kustomize FAIL "Install kustomize or kubectl to render the overlay."
  elif run_capture "$work/diagnose-render.yaml" 30 "${render[@]}" "$root/k8s/base" \
    && [[ -s $work/diagnose-render.yaml ]]; then
    report_add Kustomize PASS "The workload Kustomize base renders; no manifests were applied."
  else
    report_add Kustomize FAIL "The workload Kustomize base did not render or returned no output."
  fi
  if [[ ${available[kubectl]} == true ]]; then
    if run_capture "$work/diagnose-kubectl.json" 20 kubectl version --client -o json; then
      diagnose_checks "kubectl version" 'kubectl_version_check($target)' \
        --arg target "${settings[AKS_KUBERNETES_VERSION]}" "$work/diagnose-kubectl.json"
    else
      report_add "kubectl version" FAIL "Cannot run kubectl to inspect its client version."
    fi
  fi
  if diagnose_has_blockers; then
    report_add "online checks" UNKNOWN "Source and Azure checks were skipped until local blockers are resolved."
    return
  fi
  command_refs
  RUN_TITLE='Checking Azure prerequisites'
  diagnose_live
}
