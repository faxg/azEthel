#!/usr/bin/env bats

load test_helper

setup() {
  setup_cli
  export AZURE_RESPONSES="$TEST_ROOT/diagnose-responses.json"
  cp "$BATS_TEST_DIRNAME/fixtures/diagnose/azure.json" "$AZURE_RESPONSES"
  cp "$BATS_TEST_DIRNAME/fixtures/diagnose/az" "$TOOLS/az"
  chmod +x "$TOOLS/az"
  unset AZURE_FAIL AZURE_MALFORMED
  export AZD_VALUES='PROVISION_POSTGRES="false"'
  cat >"$TOOLS/kubectl" <<'STUB'
#!/usr/bin/env bash
printf 'kubectl %s\n' "$*" >>"$TOOL_LOG"
case "$*" in
  'version --client -o json') printf '{"clientVersion":{"major":"1","minor":"36+"}}\n' ;;
  'kustomize '*) printf 'kind: Namespace\n' ;;
  *) exit 9 ;;
esac
STUB
  cat >"$TOOLS/kustomize" <<'STUB'
#!/usr/bin/env bash
printf 'kustomize %s\n' "$*" >>"$TOOL_LOG"
printf 'kind: Namespace\n'
STUB
  chmod +x "$TOOLS/kubectl" "$TOOLS/kustomize"
}

select_azure_targets() {
  export AZD_VALUES='AZURE_SUBSCRIPTION_ID="11111111-1111-1111-1111-111111111111"
AZURE_TENANT_ID="22222222-2222-2222-2222-222222222222"
PROVISION_POSTGRES="false"'
}

set_response() {
  jq --arg key "$1" --argjson value "$2" '.[$key] = $value' "$AZURE_RESPONSES" >"$AZURE_RESPONSES.next"
  mv "$AZURE_RESPONSES.next" "$AZURE_RESPONSES"
}

assert_check() {
  printf '%s\n' "$output" | jq -e --arg name "$1" --arg status "$2" \
    '[.checks[] | select(.name == $name)] | length == 1 and .[0].status == $status' >/dev/null
}

assert_not_ready() {
  [ "$status" -eq 1 ]
  printf '%s\n' "$output" | jq -e '.command == "diagnose" and .ready == false' >/dev/null
  assert_check "application workloads" FAIL
  assert_check "application bootstrap" UNKNOWN
  assert_check "AI model compatibility" UNKNOWN
}

@test "local diagnose compiles and renders but remains explicitly blocked without pricing or live Azure calls" {
  run "$CLI" diagnose --output json
  assert_not_ready
  assert_check project PASS
  assert_check "application region" PASS
  assert_check "AI region" PASS
  assert_check "Azure CLI version" PASS
  assert_check "Bicep template" PASS
  assert_check Kustomize PASS
  assert_check "kubectl version" PASS
  assert_check "PostgreSQL administrator secret" PASS
  assert_check "source refs" UNKNOWN
  ! grep -Eq 'account show|provider list|aks get-versions|vm list-|flexible-server|unexpected curl' "$TOOL_LOG"
  ! printf '%s\n' "$output" | grep -Eiq 'pricing|retail|monthly|USD'
  [ "$(grep -c '^azd env get-values$' "$TOOL_LOG")" -eq 1 ]
}

@test "region and configuration validation do not echo unsafe selected values" {
  export AZD_VALUES='AZURE_LOCATION="eastus"
AZURE_AI_LOCATION="SENSITIVE-region"
AKS_KUBERNETES_VERSION="1.35"
POSTGRES_VERSION="SENSITIVE-version"
POSTGRES_SKU_NAME="SENSITIVE/sku"
POSTGRES_SKU_TIER="SENSITIVE-tier"
AZURE_AI_MODE="SENSITIVE-mode"
PROVISION_POSTGRES="false"'
  run "$CLI" diagnose --output json
  assert_not_ready
  assert_check "application region" FAIL
  assert_check "AI region" FAIL
  assert_check "AKS Kubernetes version" FAIL
  assert_check "PostgreSQL version" FAIL
  assert_check "PostgreSQL SKU selection" FAIL
  assert_check "PostgreSQL SKU tier" FAIL
  assert_check "AI mode" FAIL
  ! printf '%s\n' "$output" | jq -r '.checks[].detail' | grep -q SENSITIVE
}

@test "administrator password requires a secret reference only when PostgreSQL is enabled" {
  local secret expected
  for secret in '' 'SENSITIVE-password' 'akvs://sub/vault/key/extra' 'akvs://sub/vault/key'; do
    expected=FAIL
    [[ $secret != akvs://sub/vault/key ]] || expected=PASS
    export AZD_VALUES="PROVISION_POSTGRES=\"true\"
POSTGRES_ADMIN_PASSWORD=\"$secret\""
    run "$CLI" diagnose --output json
    assert_not_ready
    assert_check "PostgreSQL administrator secret" "$expected"
    ! printf '%s\n' "$output" | grep -Eq 'SENSITIVE-password|akvs://|sub/vault'
  done
  export AZD_VALUES=''
  run "$CLI" diagnose --output json
  assert_check "PostgreSQL provisioning phase" UNKNOWN
}

@test "failed or empty local builds and rendering are not successful checks and never leak stderr" {
  cat >"$TOOLS/az" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  'version --output json') printf '{"azure-cli":"2.85.0"}\n' ;;
  'bicep version') printf 'Bicep fixture\n' ;;
  'bicep build '*) printf 'SENSITIVE-password arguments\n' >&2; exit 7 ;;
  *) exit 9 ;;
esac
STUB
  printf '#!/usr/bin/env bash\nexit 0\n' >"$TOOLS/kustomize"
  run "$CLI" diagnose --output json
  assert_not_ready
  assert_check "Azure CLI version" FAIL
  assert_check "Bicep template" FAIL
  assert_check Kustomize FAIL
  ! printf '%s\n' "$output" | grep -q SENSITIVE
}

@test "missing tools are report data and kubectl can render without standalone kustomize" {
  local minimal="$TEST_ROOT/minimal-path" tool
  mkdir -p "$minimal"
  for tool in bash env jq timeout mktemp mkdir rm chmod dirname cat find git; do
    ln -s "$(command -v "$tool")" "$minimal/$tool"
  done
  cp "$TOOLS/az" "$TOOLS/azd" "$TOOLS/kubectl" "$minimal/"
  run env PATH="$minimal" "$CLI" diagnose --output json
  assert_not_ready
  assert_check kubelogin FAIL
  assert_check Kustomize PASS
  grep -q '^kubectl kustomize ' "$TOOL_LOG"
}

@test "read-only Azure checks verify context targets providers versions SKUs and the eight-vCPU boundary" {
  select_azure_targets
  run "$CLI" diagnose --check-azure --output json
  assert_not_ready
  local name
  for name in "Azure context" "azd subscription target" "azd tenant target" \
    Microsoft.Compute "AKS regional version" "app node SKU" "regional vCPU quota" \
    "app VM family vCPU quota" "PostgreSQL regional SKU"; do
    assert_check "$name" PASS
  done
  assert_check "AKS Automatic and capacity" UNKNOWN
  assert_check "PostgreSQL version and quota" UNKNOWN
  ! printf '%s\n' "$output" | grep -Eq '11111111-|22222222-'
  ! grep '^az ' "$TOOL_LOG" | grep -v '\[dynamic-install=no\]$'
  ! grep -Eq 'login|account set|register|extension (add|update)|quota list|acr build|deploy|apply|unexpected curl' "$TOOL_LOG"
  ! grep -Eq '^az (feature|extension) ' "$TOOL_LOG"
}

@test "mismatched or missing selected targets block subscription-scoped Azure requests" {
  select_azure_targets
  set_response account '{"id":"33333333-3333-3333-3333-333333333333","tenantId":"22222222-2222-2222-2222-222222222222","state":"Enabled"}'
  run "$CLI" diagnose --check-azure --output json
  assert_not_ready
  assert_check "azd subscription target" FAIL
  assert_check "Azure prerequisite scope" UNKNOWN
  ! grep -q 'provider list' "$TOOL_LOG"
  ! printf '%s\n' "$output" | grep -Eq '11111111-|22222222-|33333333-'
  export AZD_VALUES='PROVISION_POSTGRES="false"'
  run "$CLI" diagnose --check-azure --output json
  assert_check "azd subscription target" UNKNOWN
  assert_check "azd tenant target" UNKNOWN
  ! grep -q 'provider list' "$TOOL_LOG"
}

@test "malformed environment after valid targets blocks all target-dependent Azure probes" {
  select_azure_targets
  export AZD_VALUES="$AZD_VALUES"$'\nPOSTGRES_VERSION="unterminated'
  run "$CLI" diagnose --check-azure --managed-domain --output json
  assert_not_ready
  assert_check "azd environment" UNKNOWN
  assert_check "azd subscription target" UNKNOWN
  assert_check "azd tenant target" UNKNOWN
  assert_check "Azure prerequisite scope" UNKNOWN
  ! grep -Eq 'account show|provider list|aks get-versions|vm list-|flexible-server|feature show|extension list' "$TOOL_LOG"
}

@test "malformed and incomplete Azure context never imply an enabled subscription" {
  select_azure_targets
  local response
  for response in null '[]' '{"id":"11111111-1111-1111-1111-111111111111"}'; do
    set_response account "$response"
    run "$CLI" diagnose --check-azure --output json
    assert_not_ready
    assert_check "Azure context" UNKNOWN
    ! grep -q 'provider list' "$TOOL_LOG"
  done
  export AZURE_MALFORMED=account
  run "$CLI" diagnose --check-azure --output json
  assert_check "Azure context" UNKNOWN
  assert_check "azd subscription target" UNKNOWN
  ! printf '%s\n' "$output" | grep -q SENSITIVE
}

@test "absent preview restrictions family tier or usage metadata stays UNKNOWN" {
  select_azure_targets
  set_response providers '[{"namespace":"Microsoft.Compute"}]'
  set_response aks '{"orchestrators":[{"orchestratorType":"Kubernetes","orchestratorVersion":"1.36.4"}]}'
  set_response skus '[{"name":"Standard_D8as_v5","resourceType":"virtualMachines"}]'
  set_response usage '[{"name":{"value":"cores"},"limit":true,"currentValue":0}]'
  set_response postgres '[{"name":"Standard_D2s_v3"}]'
  run "$CLI" diagnose --check-azure --output json
  assert_not_ready
  local name
  for name in Microsoft.Compute "AKS regional version" "app node SKU" \
    "regional vCPU quota" "app VM family vCPU quota" "PostgreSQL regional SKU"; do
    assert_check "$name" UNKNOWN
  done
}

@test "known preview restriction insufficient quota and wrong PostgreSQL tier fail" {
  select_azure_targets
  set_response providers '[{"namespace":"Microsoft.Compute","registrationState":"NotRegistered"}]'
  set_response aks '{"orchestrators":[{"orchestratorType":"Kubernetes","orchestratorVersion":"1.36.4","isPreview":true}]}'
  set_response skus '[{"name":"Standard_D8as_v5","resourceType":"virtualMachines","family":"standardDASv5Family","restrictions":[{"type":"Location"}]}]'
  set_response usage '[{"name":{"value":"cores"},"limit":16,"currentValue":9},{"name":{"value":"standardDASv5Family"},"limit":8,"currentValue":1}]'
  set_response postgres '[{"name":"Standard_D2s_v3","tier":"Burstable"}]'
  run "$CLI" diagnose --check-azure --output json
  assert_not_ready
  local name
  for name in Microsoft.Compute "AKS regional version" "app node SKU" \
    "regional vCPU quota" "app VM family vCPU quota" "PostgreSQL regional SKU"; do
    assert_check "$name" FAIL
  done
}

@test "duplicate quota records and zone restrictions are ambiguous, not successful" {
  select_azure_targets
  set_response skus '[{"name":"Standard_D8as_v5","resourceType":"virtualMachines","family":"standardDASv5Family","restrictions":[{"type":"Zone"}]}]'
  set_response usage '[{"name":{"value":"cores"},"limit":16,"currentValue":0},{"name":{"value":"cores"},"limit":16,"currentValue":0}]'
  run "$CLI" diagnose --check-azure --output json
  assert_not_ready
  assert_check "app node SKU" UNKNOWN
  assert_check "regional vCPU quota" UNKNOWN
  assert_check "app VM family vCPU quota" UNKNOWN
}

@test "modern AKS minor and explicit patch metadata are checked without assuming preview defaults" {
  select_azure_targets
  export AZD_VALUES="$AZD_VALUES"$'\nAKS_KUBERNETES_VERSION="1.36.4"'
  set_response aks '{"values":[{"version":"1.36","isPreview":false,"patchVersions":{"1.36.4":{}}}]}'
  run "$CLI" diagnose --check-azure --output json
  assert_not_ready
  assert_check "AKS regional version" PASS
  local response
  for response in \
    '{"values":[{"version":"1.36","patchVersions":{"1.36.4":{}}}]}' \
    '{"values":[{"version":"1.36","isPreview":false}]}' \
    '{"values":[{"version":"1.36","isPreview":false,"patchVersions":{"1.36.4":null}}]}'; do
    set_response aks "$response"
    run "$CLI" diagnose --check-azure --output json
    assert_check "AKS regional version" UNKNOWN
  done
}

@test "PostgreSQL capability editions supply an explicit SKU tier without inferring missing metadata" {
  select_azure_targets
  set_response postgres '{"value":[{"supportedServerEditions":[{"name":"GeneralPurpose","supportedServerSkus":[{"name":"Standard_D2s_v3"}]}]}]}'
  run "$CLI" diagnose --check-azure --output json
  assert_not_ready
  assert_check "PostgreSQL regional SKU" PASS
  set_response postgres '[{"supportedServerEditions":[{"supportedServerSkus":[{"name":"Standard_D2s_v3"}]}]}]'
  run "$CLI" diagnose --check-azure --output json
  assert_check "PostgreSQL regional SKU" UNKNOWN
}

@test "failed Azure requests remain UNKNOWN and never disclose tool stderr" {
  select_azure_targets
  export AZURE_FAIL=providers AZURE_MALFORMED=usage
  run "$CLI" diagnose --check-azure --output json
  assert_not_ready
  assert_check providers UNKNOWN
  assert_check "compute quota" UNKNOWN
  ! printf '%s\n' "$output" | grep -q SENSITIVE
}

@test "managed-domain queries are opt-in and never register features or install extensions" {
  select_azure_targets
  run "$CLI" diagnose --check-azure --managed-domain --output json
  assert_not_ready
  assert_check "managed domain feature" PASS
  assert_check "aks-preview extension" PASS
  assert_check "managed domain prerequisites" UNKNOWN
  grep -q 'feature show' "$TOOL_LOG"
  grep -q 'extension list' "$TOOL_LOG"
  ! grep -Eq 'feature register|extension (add|update)|account set|unexpected curl' "$TOOL_LOG"
}
