#!/usr/bin/env bats

load test_helper

setup() {
  setup_cli
  export AZURE_RESPONSES="$TEST_ROOT/diagnose-responses.json"
  cp "$BATS_TEST_DIRNAME/fixtures/diagnose/azure.json" "$AZURE_RESPONSES"
  cp "$BATS_TEST_DIRNAME/fixtures/diagnose/az" "$TOOLS/az"
  chmod +x "$TOOLS/az"
  unset AZURE_FAIL AZURE_MALFORMED
  local source="$BATS_TEST_TMPDIR/source" commit
  git init --quiet --initial-branch=main "$source"
  printf 'FROM scratch\n' >"$source/Dockerfile"
  git -C "$source" add Dockerfile
  git -C "$source" -c user.name=Fixture -c user.email=fixture@example.invalid commit --quiet -m fixture
  git -C "$source" tag release
  commit=$(git -C "$source" rev-parse HEAD)
  jq -n --arg url "file://$source" --arg commit "$commit" '
    [{name:"ethelapp",url:$url,ref:"refs/tags/release",commit:$commit,
      files:["Dockerfile"],markers:{"Dockerfile":["FROM scratch"]}}] |
    . + [.[0] + {name:"ethelflow"}]' >"$TEST_ROOT/config/sources.json"
  select_azure_targets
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
  export AZD_VALUES='AZURE_ENV_NAME="fixture"
AZURE_RESOURCE_GROUP="rg-fixture"
AZURE_SUBSCRIPTION_ID="11111111-1111-1111-1111-111111111111"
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
}

@test "valid preflight is green after local, source, Azure quota and read-only preview checks" {
  export PREVIEW_PARAMS_CAPTURE="$TEST_ROOT/preview-params.json"
  export AKS_CLUSTER_ADMIN_PRINCIPAL_ID=44444444-4444-4444-4444-444444444444
  run "$CLI" diagnose --location switzerlandnorth --output json
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | jq -e '.ready and all(.checks[]; .status == "PASS")' >/dev/null
  assert_check project PASS
  assert_check "application region" PASS
  assert_check "Azure CLI version" PASS
  assert_check "Bicep template" PASS
  assert_check Kustomize PASS
  assert_check "kubectl version" PASS
  assert_check "PostgreSQL administrator secret" PASS
  assert_check ethelapp PASS
  assert_check ethelflow PASS
  assert_check "deployment preview" PASS
  assert_check "deployment identity" PASS
  jq -e '.parameters | .clusterAdminPrincipalId.value == "33333333-3333-3333-3333-333333333333" and
    .clusterAdminPrincipalIdOverride.value == "44444444-4444-4444-4444-444444444444" and
    .enableManagedHttps.value == true' "$PREVIEW_PARAMS_CAPTURE"
  assert_check "Microsoft.PolicyInsights" PASS
  assert_check "app node SKU" PASS
  assert_check "app VM family vCPU quota" PASS
  grep -q '^az deployment group what-if ' "$TOOL_LOG"
  grep -q '^az vm list-skus --location switzerlandnorth --size Standard_D2as_v6 --resource-type virtualMachines ' "$TOOL_LOG"
  ! grep -Eq '^azd (provision|env set)|^az (login|account set|deployment group create|group create)|unexpected curl' "$TOOL_LOG"
  ! printf '%s\n' "$output" | grep -Eiq 'pricing|retail|monthly|USD'
  [ "$(grep -c 'env get-values --environment fixture --no-prompt$' "$TOOL_LOG")" -eq 1 ]
}

@test "unregistered managed HTTPS is explicit and omitted from read-only what-if" {
  export PREVIEW_PARAMS_CAPTURE="$TEST_ROOT/preview-params.json"
  set_response feature "$(jq -c '.properties.state = "NotRegistered"' "$AZURE_RESPONSES")"
  run "$CLI" diagnose --output json
  assert_not_ready
  assert_check "deployment preview" UNKNOWN
  printf '%s\n' "$output" | jq -e '
    any(.checks[]; .name == "deployment preview" and
      (.detail | contains("DefaultDomainPreview is not registered") and contains("What-if omits managed HTTPS")))
  ' >/dev/null
  jq -e '.parameters.enableManagedHttps.value == false' "$PREVIEW_PARAMS_CAPTURE"
  ! grep -q '^az feature register ' "$TOOL_LOG"
  ! grep -q '^az deployment group create ' "$TOOL_LOG"
}

@test "diagnose emits descriptive progress without changing JSON output" {
  run --separate-stderr env AZETHEL_TUI_SOCKET=fixture "$CLI" diagnose --output json
  [ "$status" -eq 0 ]
  jq -e '.command == "diagnose" and .ready' <<<"$output"
  [[ "$stderr" == *$'AZETHEL_PROGRESS\tChecking local prerequisites'* &&
     "$stderr" == *$'AZETHEL_PROGRESS\tChecking ethelapp source'* &&
     "$stderr" == *$'AZETHEL_PROGRESS\tChecking AKS regional version'* &&
     "$stderr" == *$'AZETHEL_PROGRESS\tPreviewing infrastructure changes'* ]]
}

@test "preflight reports unregistered PolicyInsights with administrator remediation" {
  set_response providers "$(jq -c '.providers | map(if .namespace == "Microsoft.PolicyInsights" then
    .registrationState="NotRegistered" else . end)' "$AZURE_RESPONSES")"
  run "$CLI" diagnose --output json
  assert_not_ready
  assert_check "Microsoft.PolicyInsights" FAIL
  jq -e '.checks[] | select(.name == "Microsoft.PolicyInsights") |
    .remediation.action | contains("subscription administrator")' <<<"$output"
  ! grep -q '^az provider register' "$TOOL_LOG"
}

@test "app node checks distinguish the selected SKU from a different SKU" {
  run jq -nc -L "$TEST_ROOT/scripts/filters" '
    include "checks";
    [
      {name:"Standard_D2as_v6", resourceType:"virtualMachines",
        family:"standardDav6Family", restrictions:[]},
      {name:"Standard_D8as_v5", resourceType:"virtualMachines",
        family:"standardDASv5Family", restrictions:[{type:"Location"}]}
    ] |
    {
      selected: app_node_sku_check,
      family: app_vm_family,
      restricted: ((.[0].restrictions = [{type:"Location"}] | .[1].restrictions = []) | app_node_sku_check),
      missing: (.[1:] | app_node_sku_check)
    }'
  [ "$status" -eq 0 ]
  jq -e '.selected.status == "PASS" and .family == "standardDav6Family" and
    .restricted.status == "FAIL" and (.restricted.detail | contains("Standard_D2as_v6")) and
    .missing.status == "FAIL" and (.missing.detail | contains("Standard_D2as_v6"))' <<<"$output"
}

@test "Azure CLI default AKS version with official support and null preview metadata is recognized" {
  run jq -nc -L "$TEST_ROOT/scripts/filters" '
    include "checks";
    {values:[{version:"1.36", isPreview:null, isDefault:true, capabilities:{supportPlan:["KubernetesOfficial"]}}]} |
    [ (aks_version_check("1.36").status),
      (del(.values[0].capabilities) | aks_version_check("1.36").status),
      (.values[0].isPreview = true | aks_version_check("1.36").status) ]'
  [ "$status" -eq 0 ]
  [ "$output" = '["PASS","UNKNOWN","FAIL"]' ]
}

@test "shared node sizing drives SKU queries and the exact quota threshold" {
  jq '.data.APP_NODE_VM_SKU="Standard_D16as_v5" | .data.APP_NODE_VCPUS="16" |
    .data.APP_NODE_REPLICAS="2"' "$TEST_ROOT/config/settings.json" >"$TEST_ROOT/config/settings.next"
  mv "$TEST_ROOT/config/settings.next" "$TEST_ROOT/config/settings.json"
  set_response skus '[{"name":"Standard_D16as_v5","resourceType":"virtualMachines",
    "family":"standardDASv5Family","restrictions":[]}]'
  set_response usage '[{"name":{"value":"cores"},"limit":"10","currentValue":"0"},
    {"name":{"value":"standardDASv5Family"},"limit":"10","currentValue":"0"}]'
  run "$CLI" diagnose --output json
  assert_not_ready
  assert_check "app node SKU" PASS
  assert_check "regional vCPU quota" FAIL
  assert_check "app VM family vCPU quota" FAIL
  grep -q '^az vm list-skus --location swedencentral --size Standard_D16as_v5 ' "$TOOL_LOG"

  run jq -n -L "$TEST_ROOT/scripts/filters" '
    include "checks";
    [31,32] | map(. as $available |
      [{name:{value:"cores"},limit:$available,currentValue:0},
       {name:{value:"fixtureFamily"},limit:$available,currentValue:0}] |
      [compute_quota_checks("fixtureFamily")]) |
    all(.[0][]; .status == "FAIL") and all(.[1][]; .status == "PASS")'
  [ "$status" -eq 0 ]
  [ "$output" = true ]
}

@test "[heavy] preview uses effective defaults and placeholders without revealing real credentials" {
  export PREVIEW_PARAMS_CAPTURE="$TEST_ROOT/preview-params.json"
  export AZD_VALUES="$AZD_VALUES"$'\nPOSTGRES_ADMIN_PASSWORD="akvs://11111111-1111-1111-1111-111111111111/vault/key"'
  run "$CLI" diagnose --location northeurope --output json
  [ "$status" -eq 0 ]
  jq -e '.parameters.location.value == "northeurope" and
    .parameters.kubernetesVersion.value == "1.36" and
    .parameters.provisionPostgres.value == "true" and
    .parameters.postgresAdminPassword.value == "PreviewOnly123!NotARealPassword"' "$PREVIEW_PARAMS_CAPTURE"
  ! grep -Eq 'akvs://|vault/key|accessToken|"token"' "$TOOL_LOG" "$PREVIEW_PARAMS_CAPTURE"
  [[ "$output" != *akvs://* && "$output" != *'"token"'* ]]
  grep -q -- '--validation-level Provider' "$TOOL_LOG"
}

@test "[heavy] skip-postgres checks the selected infrastructure without a PostgreSQL SKU query" {
  export PREVIEW_PARAMS_CAPTURE="$TEST_ROOT/preview-params.json"
  export AZD_VALUES="$AZD_VALUES"$'\nPOSTGRES_VERSION="bad"\nPOSTGRES_SKU_NAME="bad/sku"\nPOSTGRES_SKU_TIER="bad"'
  run "$CLI" diagnose --skip-postgres --output json
  [ "$status" -eq 0 ]
  jq -e '.parameters.provisionPostgres.value == "false" and
    .parameters.postgresAdminPassword.value == "" and
    .parameters.postgresVersion.value == "16" and
    .parameters.postgresSkuName.value == "Standard_B2s" and
    .parameters.postgresSkuTier.value == "Burstable"' "$PREVIEW_PARAMS_CAPTURE"
  ! grep -q 'postgres flexible-server list-skus' "$TOOL_LOG"
}

@test "[heavy] preview authorization, invalid output and ignored changes block preflight without leaking errors" {
  export AZURE_FAIL=preview PREVIEW_ERROR='AuthorizationFailed SENSITIVE-password'
  run "$CLI" diagnose --output json
  assert_not_ready
  assert_check "deployment preview" FAIL
  [[ "$output" != *SENSITIVE* ]]
  unset AZURE_FAIL PREVIEW_ERROR
  local response
  for response in '{"changes":[{"changeType":"Ignore"}]}' '{"changes":[{"changeType":"Unsupported"}]}' '{}' '{"error":{"code":"failure"},"changes":[]}'; do
    set_response preview "$response"
    run "$CLI" diagnose --output json
    assert_not_ready
    assert_check "deployment preview" UNKNOWN
  done
  set_response preview '{"changes":[{"changeType":"Delete"}]}'
  run "$CLI" diagnose --output json
  assert_not_ready
  assert_check "deployment preview" FAIL
}

@test "[heavy] missing azd auth, differing deployment identities and missing resource group block preflight" {
  export AZD_AUTH_FAIL=true
  run "$CLI" diagnose --output json
  assert_not_ready
  assert_check "azd authentication" FAIL
  printf '%s\n' "$output" | jq -e '
    any(.checks[]; .name == "azd authentication" and
      (.remediation.action | contains("azd auth login --use-device-code")) and
      (.remediation.action | contains("./azethel menu"))) and
    any(.next_steps[]; contains("azd auth login --use-device-code"))' >/dev/null
  run "$CLI" diagnose --no-progress --verbose
  [ "$status" -eq 1 ]
  [[ "$output" == *'azd authentication'* && "$output" == *'--use-device-code'* ]]
  ! grep -q 'account show\|deployment group what-if' "$TOOL_LOG"
  unset AZD_AUTH_FAIL
  : >"$TOOL_LOG"
  export AZD_PRINCIPAL=44444444-4444-4444-4444-444444444444
  run "$CLI" diagnose --output json
  assert_not_ready
  assert_check "deployment identity" FAIL
  printf '%s\n' "$output" | jq -e '
    any(.checks[]; .name == "deployment identity" and
      (.remediation.action | contains("azd auth login --use-device-code")))' >/dev/null
  ! grep -q 'deployment group what-if' "$TOOL_LOG"
  [[ "$output" != *44444444-* ]]
  unset AZD_PRINCIPAL
  : >"$TOOL_LOG"
  export AZD_VALUES='AZURE_ENV_NAME="fixture"
AZURE_SUBSCRIPTION_ID="11111111-1111-1111-1111-111111111111"
AZURE_TENANT_ID="22222222-2222-2222-2222-222222222222"'
  run "$CLI" diagnose --output json
  assert_not_ready
  assert_check "resource group" FAIL
  ! grep -q 'deployment group what-if' "$TOOL_LOG"
}

@test "missing source ref fails and local failures prevent online calls" {
  run "$CLI" diagnose --app-ref refs/heads/not-present --output json
  assert_not_ready
  assert_check ethelapp FAIL
  : >"$TOOL_LOG"
  run "$CLI" diagnose --location eastus --output json
  assert_not_ready
  assert_check "online checks" UNKNOWN
  ! grep -Eq 'account show|auth login|auth token|deployment group what-if|vm list' "$TOOL_LOG"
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
  ! printf '%s\n' "$output" | jq -r '.checks[].detail' | grep -q SENSITIVE

  select_azure_targets
  run "$CLI" diagnose --ai-location eastus --output json
  assert_not_ready
  assert_check "application region" PASS
  assert_check "AI region" FAIL
  assert_check "online checks" UNKNOWN
}

@test "[heavy] PostgreSQL defaults to an internally managed secret and rejects plaintext credentials" {
  local secret expected
  for secret in '' 'SENSITIVE-password' 'akvs://sub/vault/key/extra' 'akvs://11111111-1111-1111-1111-111111111111/vault/key'; do
    expected=FAIL
    [[ -n "$secret" && $secret != akvs://11111111-1111-1111-1111-111111111111/vault/key ]] || expected=PASS
    export AZD_VALUES="PROVISION_POSTGRES=\"true\"
POSTGRES_ADMIN_PASSWORD=\"$secret\""
    run "$CLI" diagnose --output json
    assert_check "PostgreSQL administrator secret" "$expected"
    ! printf '%s\n' "$output" | grep -Eq 'SENSITIVE-password|akvs://|sub/vault'
  done
  export AZD_VALUES=''
  run "$CLI" diagnose --output json
  assert_check "PostgreSQL administrator secret" PASS
  ! printf '%s\n' "$output" | grep -q 'Set PROVISION_POSTGRES=false'
  export AZD_VALUES='PROVISION_POSTGRES="maybe"'
  run "$CLI" diagnose --output json
  assert_check "PostgreSQL administrator secret" PASS
}

@test "diagnose reports actionable remediation and help links instead of completed progress" {
  export AZD_VALUES='AZURE_LOCATION="eastus"'
  run "$CLI" diagnose --output json
  assert_not_ready
  printf '%s\n' "$output" | jq -e '
    all(.checks[] | select(.status != "PASS");
      (.remediation.action | length > 0) and (.remediation.url | startswith("https://"))) and
    any(.next_steps[]; contains("Select an allowed EU region")) and
    all(.next_steps[]; (startswith("Checking") or startswith("Compiling")) | not)'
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

@test "[heavy] read-only Azure checks verify context versions SKUs and the app-node quota minimum" {
  select_azure_targets
  run "$CLI" diagnose --check-azure --output json
  [ "$status" -eq 0 ]
  local name
  for name in "Azure context" "azd subscription target" "azd tenant target" \
    "AKS regional version" "app node SKU" "regional vCPU quota" \
    "app VM family vCPU quota" "PostgreSQL regional SKU"; do
    assert_check "$name" PASS
  done
  ! printf '%s\n' "$output" | grep -Eq '11111111-|22222222-'
  ! grep '^az ' "$TOOL_LOG" | grep -v '\[dynamic-install=no\]$'
  ! grep -Eq '^az (login|account set|deployment group create|group create)|register|extension (add|update)|acr build|apply|unexpected curl' "$TOOL_LOG"
  grep -q '^az feature show ' "$TOOL_LOG"
  ! grep -Eq '^az feature register |^az extension ' "$TOOL_LOG"
}

@test "[heavy] mismatched or missing selected targets block subscription-scoped Azure requests" {
  select_azure_targets
  set_response account '{"id":"33333333-3333-3333-3333-333333333333","tenantId":"22222222-2222-2222-2222-222222222222","state":"Enabled"}'
  run "$CLI" diagnose --check-azure --output json
  assert_not_ready
  assert_check "azd subscription target" FAIL
  assert_check "Azure prerequisite scope" UNKNOWN
  ! grep -q 'provider list' "$TOOL_LOG"
  ! printf '%s\n' "$output" | grep -Eq '11111111-|22222222-|33333333-'
  export AZD_VALUES='AZURE_ENV_NAME="fixture"
AZURE_RESOURCE_GROUP="rg-fixture"'
  run "$CLI" diagnose --check-azure --output json
  assert_check "azd subscription target" UNKNOWN
  assert_check "azd tenant target" UNKNOWN
  printf '%s\n' "$output" | jq -e '
    any(.checks[]; .name == "azd subscription target" and
      (.remediation.commands | index("azd env set AZURE_SUBSCRIPTION_ID \"<subscription-id>\"") != null)) and
    any(.checks[]; .name == "azd tenant target" and
      (.remediation.commands | index("azd env set AZURE_TENANT_ID \"<tenant-id>\"") != null))' >/dev/null
  run "$CLI" diagnose --no-progress --verbose
  [ "$status" -eq 1 ]
  [[ "$output" == *'azd env set AZURE_SUBSCRIPTION_ID "<subscription-id>"'* &&
     "$output" == *'azd env set AZURE_TENANT_ID "<tenant-id>"'* &&
     "$output" != *'Operator -'* ]]
  run env -u NO_COLOR TERM=xterm-256color script -qec 'stty cols 100 rows 30; "$CLI" diagnose --no-progress --verbose' /dev/null
  [ "$status" -eq 1 ]
  printf '%s' "$output" | jq -Rse '
    test("\u001b\\[[0-9;]*m *\\$ azd env set AZURE_SUBSCRIPTION_ID")' >/dev/null
  ! grep -q 'provider list' "$TOOL_LOG"
}

@test "malformed environment after valid targets blocks all target-dependent Azure probes" {
  select_azure_targets
  export AZD_VALUES="$AZD_VALUES"$'\nPOSTGRES_VERSION="unterminated'
  run "$CLI" diagnose --check-azure --managed-domain --output json
  assert_not_ready
  assert_check "azd environment" UNKNOWN
  assert_check "online checks" UNKNOWN
  ! grep -Eq 'account show|provider list|aks get-versions|vm list-|flexible-server|feature show|extension list' "$TOOL_LOG"
}

@test "[heavy] malformed and incomplete Azure context never imply an enabled subscription" {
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

@test "[heavy] absent preview restrictions family tier or usage metadata stays UNKNOWN" {
  select_azure_targets
  set_response providers '[{"namespace":"Microsoft.Compute"}]'
  set_response aks '{"orchestrators":[{"orchestratorType":"Kubernetes","orchestratorVersion":"1.36.4"}]}'
  set_response skus '[{"name":"Standard_D2as_v6","resourceType":"virtualMachines"}]'
  set_response usage '[{"name":{"value":"cores"},"limit":true,"currentValue":0}]'
  set_response postgres '[{"name":"Standard_B2s"}]'
  run "$CLI" diagnose --check-azure --output json
  assert_not_ready
  local name
  for name in "AKS regional version" "app node SKU" \
    "regional vCPU quota" "app VM family vCPU quota" "PostgreSQL regional SKU"; do
    assert_check "$name" UNKNOWN
  done
}

@test "[heavy] known preview restriction insufficient quota and wrong PostgreSQL tier fail" {
  select_azure_targets
  set_response providers '[{"namespace":"Microsoft.Compute","registrationState":"NotRegistered"}]'
  set_response aks '{"orchestrators":[{"orchestratorType":"Kubernetes","orchestratorVersion":"1.36.4","isPreview":true}]}'
  set_response skus '[{"name":"Standard_D2as_v6","resourceType":"virtualMachines","family":"standardDav6Family","restrictions":[{"type":"Location"}]}]'
  set_response usage '[{"name":{"value":"cores"},"limit":"10","currentValue":"9"},{"name":{"value":"standardDav6Family"},"limit":"10","currentValue":"9"}]'
  set_response postgres '[{"name":"Standard_B2s","tier":"GeneralPurpose"}]'
  run "$CLI" diagnose --check-azure --output json
  assert_not_ready
  local name
  for name in "AKS regional version" "app node SKU" \
    "regional vCPU quota" "app VM family vCPU quota" "PostgreSQL regional SKU"; do
    assert_check "$name" FAIL
  done
}

@test "[heavy] duplicate quota records and zone restrictions are ambiguous, not successful" {
  select_azure_targets
  set_response skus '[{"name":"Standard_D2as_v6","resourceType":"virtualMachines","family":"standardDav6Family","restrictions":[{"type":"Zone"}]}]'
  set_response usage '[{"name":{"value":"cores"},"limit":16,"currentValue":0},{"name":{"value":"cores"},"limit":16,"currentValue":0}]'
  run "$CLI" diagnose --check-azure --output json
  assert_not_ready
  assert_check "app node SKU" UNKNOWN
  assert_check "regional vCPU quota" UNKNOWN
  assert_check "app VM family vCPU quota" UNKNOWN
}

@test "[heavy] modern AKS minor and explicit patch metadata are checked without assuming preview defaults" {
  select_azure_targets
  export AZD_VALUES="$AZD_VALUES"$'\nAKS_KUBERNETES_VERSION="1.36.4"'
  set_response aks '{"values":[{"version":"1.36","isPreview":false,"patchVersions":{"1.36.4":{}}}]}'
  run "$CLI" diagnose --check-azure --output json
  [ "$status" -eq 0 ]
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

@test "[heavy] PostgreSQL capability editions supply an explicit SKU tier without inferring missing metadata" {
  select_azure_targets
  set_response postgres '{"value":[{"supportedServerEditions":[{"name":"Burstable","supportedServerSkus":[{"name":"Standard_B2s"}]}]}]}'
  run "$CLI" diagnose --check-azure --output json
  [ "$status" -eq 0 ]
  assert_check "PostgreSQL regional SKU" PASS
  set_response postgres '[{"supportedServerEditions":[{"supportedServerSkus":[{"name":"Standard_B2s"}]}]}]'
  run "$CLI" diagnose --check-azure --output json
  assert_check "PostgreSQL regional SKU" UNKNOWN
}

@test "[heavy] failed Azure requests remain UNKNOWN and never disclose tool stderr" {
  select_azure_targets
  export AZURE_FAIL=preview AZURE_MALFORMED=usage
  run "$CLI" diagnose --check-azure --output json
  assert_not_ready
  assert_check "deployment preview" UNKNOWN
  assert_check "compute quota" UNKNOWN
  ! printf '%s\n' "$output" | grep -q SENSITIVE
}

@test "[heavy] preview reads managed-domain state while detailed reporting remains opt-in and read-only" {
  select_azure_targets
  run "$CLI" diagnose --check-azure --output json
  [ "$status" -eq 0 ]
  assert_check "deployment preview" PASS
  printf '%s\n' "$output" | jq -e '
    all(.checks[]; .name != "managed domain feature" and .name != "aks-preview extension")
  ' >/dev/null
  grep -q 'feature show' "$TOOL_LOG"
  ! grep -q 'extension list' "$TOOL_LOG"

  : >"$TOOL_LOG"
  run "$CLI" diagnose --check-azure --managed-domain --output json
  [ "$status" -eq 0 ]
  assert_check "managed domain feature" PASS
  assert_check "aks-preview extension" PASS
  grep -q 'feature show' "$TOOL_LOG"
  grep -q 'extension list' "$TOOL_LOG"
  ! grep -Eq 'feature register|extension (add|update)|account set|unexpected curl' "$TOOL_LOG"
}
