#!/usr/bin/env bash

preflight_add() {
  printf '%s\0%s\0%s\0' "$1" "$2" "$3" >>"$work/preflight-checks.records"
}

# Evaluate a checks.jq filter and forward each {name, status, detail} record to
# the supplied sink function (preflight_add or report_add).
preflight_eval_checks() {
  local sink=$1 name=$2 expression=$3 check_name status detail
  shift 3
  if ! jq -rs -L "$root/scripts/filters" \
    "include \"checks\"; (if length == 1 then .[0] else null end) | $expression | [.name, .status, .detail] | @tsv" "$@" \
    >"$work/eval-checks.tsv" 2>/dev/null; then
    "$sink" "$name" UNKNOWN "The response could not be interpreted; inspect the tool directly."
    return
  fi
  while IFS=$'\t' read -r check_name status detail; do
    "$sink" "$check_name" "$status" "$detail"
  done <"$work/eval-checks.tsv"
}

preflight_checks() {
  preflight_eval_checks preflight_add "$@"
}

preflight_identity() {
  local subscription=$1 tenant=$2 source token_file
  local RUN_TITLE='Verifying Azure CLI and azd identity'
  PREFLIGHT_STATUS=UNKNOWN
  PREFLIGHT_DETAIL='Cannot verify the Azure CLI and azd identity from their management tokens.'
  for source in az azd; do
    token_file="$work/preflight-$source-token.json"
    if [[ $source == az ]]; then
      if ! run_capture "$token_file" 30 env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no \
        az account get-access-token --resource https://management.azure.com/ --subscription "$subscription" \
        --output json --only-show-errors; then
        PREFLIGHT_DETAIL='Cannot obtain an Azure CLI management token for the selected subscription.'
        return 1
      fi
    elif ! run_capture "$token_file" 30 env AZD_NON_INTERACTIVE=true \
      azd auth token --scope https://management.azure.com/.default --tenant-id "$tenant" --output json --no-prompt; then
      PREFLIGHT_DETAIL='Cannot obtain an azd management token for the selected tenant.'
      return 1
    fi
    if ! jq -Sc '
      (.accessToken // .token) | strings | split(".") |
      select(length == 3) | .[1] | gsub("-"; "+") | gsub("_"; "/") |
      . + ("=" * ((4 - (length % 4)) % 4)) | @base64d | fromjson |
      {oid, tid} | select(all(.[]; type == "string" and
        test("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"))) |
      with_entries(.value |= ascii_downcase)' "$token_file" >"$work/preflight-$source-principal.json" 2>/dev/null ||
      [[ ! -s "$work/preflight-$source-principal.json" ]]; then
      rm -f -- "$token_file"
      return 1
    fi
    rm -f -- "$token_file"
  done
  if ! cmp -s "$work/preflight-az-principal.json" "$work/preflight-azd-principal.json"; then
    PREFLIGHT_STATUS=FAIL
    PREFLIGHT_DETAIL='Azure CLI and azd use different principals or tenants; sign in to both with the same deployment identity.'
    return 1
  fi
  PREFLIGHT_STATUS=PASS
  PREFLIGHT_DETAIL='Azure CLI and azd use the same deployment principal and tenant.'
}

preflight_node_prerequisites() {
  local subscription=$1 location=$2 family=""
  local RUN_TITLE='Checking AKS regional version'
  : >"$work/preflight-checks.records"
  if run_capture "$work/preflight-aks.json" 90 \
    env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no AZURE_CORE_COLLECT_TELEMETRY=no \
    az aks get-versions --location "$location" --subscription "$subscription" --output json --only-show-errors; then
    preflight_checks "AKS regional version" 'aks_version_check($version)' --arg version "${settings[AKS_KUBERNETES_VERSION]}" "$work/preflight-aks.json"
  else
    preflight_add "AKS regional version" UNKNOWN "The regional AKS version query failed or timed out."
  fi
  RUN_TITLE='Checking app node availability'
  if run_capture "$work/preflight-skus.json" 90 \
    env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no AZURE_CORE_COLLECT_TELEMETRY=no \
    az vm list-skus --location "$location" --size "${platform_settings[APP_NODE_VM_SKU]}" \
    --resource-type virtualMachines --all --subscription "$subscription" --output json --only-show-errors; then
    preflight_checks "app node SKU" app_node_sku_check "$work/preflight-skus.json"
    family=$(jq -rs -L "$root/scripts/filters" \
      'include "checks"; (if length == 1 then .[0] else null end) | app_vm_family' \
      "$work/preflight-skus.json" 2>/dev/null) || family=""
  else
    preflight_add "app node SKU" UNKNOWN "The node SKU query failed or timed out."
  fi
  RUN_TITLE='Checking compute quota'
  if run_capture "$work/preflight-usage.json" 90 \
    env AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no AZURE_CORE_COLLECT_TELEMETRY=no \
    az vm list-usage --location "$location" --subscription "$subscription" --output json --only-show-errors; then
    preflight_checks "compute quota" 'compute_quota_checks($family)' --arg family "$family" "$work/preflight-usage.json"
  else
    preflight_add "regional vCPU quota" UNKNOWN "The compute usage query failed or timed out."
    preflight_add "app VM family vCPU quota" UNKNOWN "The compute usage query failed or timed out."
  fi
}
