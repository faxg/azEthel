#!/usr/bin/env bash
# Shared CLI state is supplied by the dispatcher; single-quoted expressions are jq programs.
# shellcheck disable=SC2016,SC2154

# These filters emit only fixed descriptions and validated numeric quantities,
# never tool output, IDs, secret values or command arguments.
diagnose_checks() {
  local name=$1 expression=$2
  shift 2
  if ! jq -rs -L "$root/scripts/filters" \
    "include \"checks\"; (if length == 1 then .[0] else null end) | $expression | [.name, .status, .detail] | @tsv" "$@" \
    >"$work/diagnose-checks.tsv" 2>/dev/null; then
    report_add "$name" UNKNOWN "The response could not be interpreted; inspect the tool directly."
    return
  fi
  local check_name status detail
  while IFS=$'\t' read -r check_name status detail; do
    report_add "$check_name" "$status" "$detail"
  done <"$work/diagnose-checks.tsv"
}

diagnose_azure_query() {
  local name=$1 expression=$2
  shift 2
  if run_capture "$work/diagnose-azure.json" 90 \
    env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no AZURE_CORE_COLLECT_TELEMETRY=no \
    az "$@" --output json --only-show-errors; then
    diagnose_checks "$name" "$expression" "$work/diagnose-azure.json"
  else
    report_add "$name" UNKNOWN "The read-only Azure query failed or timed out; inspect Azure CLI directly."
  fi
}

diagnose_regions() {
  local policy="$root/config/eu-data-boundary-regions.txt"
  local key name region line allowed
  if [[ ! -r $policy || ! -f $policy ]]; then
    report_add regions FAIL "The checked-in EU region policy cannot be read."
    return
  fi
  for key in AZURE_LOCATION AZURE_AI_LOCATION; do
    name="application region"
    [[ $key != AZURE_AI_LOCATION ]] || name="AI region"
    region=${settings[$key]}
    allowed=false
    while IFS= read -r line || [[ -n $line ]]; do
      line=${line#"${line%%[![:space:]]*}"}
      line=${line%"${line##*[![:space:]]}"}
      [[ -n $line && $line != \#* && $line == "$region" ]] && allowed=true
    done <"$policy"
    if [[ -z $region ]]; then
      report_add "$name" UNKNOWN "Select a region explicitly."
    elif [[ $allowed == true ]]; then
      report_add "$name" PASS "The selected region is in the EU policy; service availability is not established."
      [[ $key != AZURE_LOCATION ]] || diagnose_location=$region
    else
      report_add "$name" FAIL "The selected region is not in the checked-in EU policy."
    fi
  done
}

diagnose_live() {
  local subscription="" expression
  if [[ -n ${SETTINGS_ERROR:-} ]]; then
    report_add "Azure context" UNKNOWN "Context alignment cannot be verified until the selected azd environment can be read completely."
    report_add "azd subscription target" UNKNOWN "The selected azd environment is incomplete; partially parsed targets are not used."
    report_add "azd tenant target" UNKNOWN "The selected azd environment is incomplete; partially parsed targets are not used."
    report_add "Azure prerequisite scope" UNKNOWN "Target-dependent Azure checks were skipped because the selected azd environment could not be read completely."
    return
  fi
  report_step "Checking read-only Azure prerequisites"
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

  diagnose_azure_query providers provider_checks provider list --subscription "$subscription"
  if [[ $managed_domain == true ]]; then
    diagnose_azure_query "managed domain feature" managed_domain_check feature show \
      --namespace Microsoft.ContainerService --name DefaultDomainPreview --subscription "$subscription"
    diagnose_azure_query "aks-preview extension" aks_preview_check extension list
  fi
  if [[ -z $diagnose_location ]]; then
    report_add "Azure regional prerequisites" UNKNOWN "Select a permitted application region before querying regional availability."
    return
  fi

  # Configured values stay in jq arguments, not executable filter text.
  expression='aks_version_check($version)'
  if run_capture "$work/diagnose-aks.json" 90 \
    env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no AZURE_CORE_COLLECT_TELEMETRY=no \
    az aks get-versions --location "$diagnose_location" --subscription "$subscription" --output json --only-show-errors; then
    diagnose_checks "AKS regional version" "$expression" --arg version "${settings[AKS_KUBERNETES_VERSION]}" "$work/diagnose-aks.json"
  else
    report_add "AKS regional version" UNKNOWN "The regional AKS version query failed or timed out."
  fi
  local family=""
  if run_capture "$work/diagnose-skus.json" 90 \
    env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no AZURE_CORE_COLLECT_TELEMETRY=no \
    az vm list-skus --location "$diagnose_location" --size Standard_D8as_v5 \
    --resource-type virtualMachines --all --subscription "$subscription" --output json --only-show-errors; then
    diagnose_checks "app node SKU" app_node_sku_check "$work/diagnose-skus.json"
    family=$(jq -rs -L "$root/scripts/filters" \
      'include "checks"; (if length == 1 then .[0] else null end) | app_vm_family' \
      "$work/diagnose-skus.json" 2>/dev/null) || family=""
  else
    report_add "app node SKU" UNKNOWN "The node SKU query failed or timed out."
  fi
  if run_capture "$work/diagnose-usage.json" 90 \
    env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no AZURE_CORE_COLLECT_TELEMETRY=no \
    az vm list-usage --location "$diagnose_location" --subscription "$subscription" --output json --only-show-errors; then
    diagnose_checks "compute quota" 'compute_quota_checks($family)' --arg family "$family" "$work/diagnose-usage.json"
  else
    report_add "regional vCPU quota" UNKNOWN "The compute usage query failed or timed out."
    report_add "app VM family vCPU quota" UNKNOWN "The compute usage query failed or timed out."
  fi
  if run_capture "$work/diagnose-postgres.json" 90 \
    env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no AZURE_CORE_COLLECT_TELEMETRY=no \
    az postgres flexible-server list-skus --location "$diagnose_location" --subscription "$subscription" --output json --only-show-errors; then
    diagnose_checks "PostgreSQL regional SKU" 'postgres_sku_check($sku; $tier)' \
      --arg sku "${settings[POSTGRES_SKU_NAME]}" --arg tier "${settings[POSTGRES_SKU_TIER]}" "$work/diagnose-postgres.json"
  else
    report_add "PostgreSQL regional SKU" UNKNOWN "The PostgreSQL SKU query failed or timed out."
  fi
  report_add "AKS Automatic and capacity" UNKNOWN "Version and SKU listings do not establish Automatic regional support, network quotas, system/surge or gateway headroom, or live allocation."
  report_add "PostgreSQL version and quota" UNKNOWN "Regional version support, pgvector availability, quota and allocation require separate verification."
}

command_diagnose() {
  local tool missing=false bicep=false
  local diagnose_location=""
  local -A available=()
  report_step "Checking local tools and configuration"
  if [[ -n ${SETTINGS_ERROR:-} ]]; then
    report_add "azd environment" UNKNOWN "Cannot fully read the selected azd environment; inspect its configuration directly."
  fi
  for tool in git az azd kubectl kubelogin; do
    if command -v "$tool" >/dev/null 2>&1; then
      available[$tool]=true
      report_add "$tool" PASS "Available on PATH."
    else
      available[$tool]=false
      report_add "$tool" FAIL "Install the required tool and ensure it is on PATH."
    fi
  done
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
  for tool in azure.yaml infra/main.bicep infra/main.parameters.json k8s/base/kustomization.yaml k8s/overlays/azure-demo/kustomization.yaml; do
    [[ -f $root/$tool && -r $root/$tool ]] || missing=true
  done
  if [[ $missing == false ]]; then
    report_add project PASS "Required deployment files are present."
  else
    report_add project FAIL "One or more required deployment files are missing or unreadable."
  fi
  diagnose_regions
  # A potential plaintext password must not appear in jq's process arguments.
  diagnose_checks configuration \
    '{aks: $aks, pg_version: $pg_version, pg_sku: $pg_sku, pg_tier: $pg_tier, ai_mode: $ai_mode, phase: $phase, secret: $secret} | configuration_checks' -n \
    --arg aks "${settings[AKS_KUBERNETES_VERSION]}" \
    --arg pg_version "${settings[POSTGRES_VERSION]}" \
    --arg pg_sku "${settings[POSTGRES_SKU_NAME]}" --arg pg_tier "${settings[POSTGRES_SKU_TIER]}" \
    --arg ai_mode "${settings[AZURE_AI_MODE]}" \
    --arg phase "${env_values[PROVISION_POSTGRES]-}" \
    --rawfile secret <(printf '%s' "${env_values[POSTGRES_ADMIN_PASSWORD]-}")
  if [[ $bicep == true ]]; then
    report_step "Compiling infrastructure and rendering manifests"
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
  elif run_capture "$work/diagnose-render.yaml" 30 "${render[@]}" "$root/k8s/overlays/azure-demo" \
    && [[ -s $work/diagnose-render.yaml ]]; then
    report_add Kustomize PASS "The Azure demo overlay renders; no manifests were applied."
  else
    report_add Kustomize FAIL "The Azure demo overlay did not render or returned no output."
  fi
  if [[ ${available[kubectl]} == true ]]; then
    if run_capture "$work/diagnose-kubectl.json" 20 kubectl version --client -o json; then
      diagnose_checks "kubectl version" 'kubectl_version_check($target)' \
        --arg target "${settings[AKS_KUBERNETES_VERSION]}" "$work/diagnose-kubectl.json"
    else
      report_add "kubectl version" UNKNOWN "Cannot inspect the client version; compatibility is not verified."
    fi
  fi
  if [[ $check_refs == true || $app_ref_set == true || $flow_ref_set == true ]]; then
    command_refs
  else
    report_add "source refs" UNKNOWN "Run diagnose --check-refs to verify both selected sources."
  fi
  report_add "application workloads" FAIL "Application Deployments, Services, probes, bootstrap Jobs, NetworkPolicies, Gateway and HTTPRoute are not implemented."
  report_add "application bootstrap" UNKNOWN "Installation model catalog, derivation registry, OIDC, separate database roles, grants and DSN handoff are not implemented or verified."
  report_add "source image builds" UNKNOWN "Clean source image builds and immutable digests are not verified."
  report_add "public hostname and TLS" UNKNOWN "Customer hostname/certificate or explicitly opted-in managed-domain Gateway configuration is not verified."
  if [[ $managed_domain == true ]]; then
    report_add "managed domain prerequisites" UNKNOWN "Preview consent, regional support, Gateway and add-on configuration remain unverified."
  fi
  if [[ $check_azure == true ]]; then
    if [[ ${available[az]} == true ]]; then
      diagnose_live
    else
      report_add "Azure context" UNKNOWN "Read-only Azure checks require Azure CLI; no sign-in or context changes were attempted."
    fi
  fi
  report_add "Azure readiness" UNKNOWN "Full permissions, services, model compatibility, network and system/surge headroom, and live capacity are not verified."
}
