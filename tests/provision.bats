#!/usr/bin/env bats
load test_helper

setup() {
  setup_cli
  export AZD_STATE="$TEST_ROOT/environment.json" VAULT_SECRET="$TEST_ROOT/vault-secret"
  cat >"$AZD_STATE" <<'JSON'
{"AZURE_ENV_NAME":"test","AZURE_RESOURCE_GROUP":"rg-fixture","AZURE_SUBSCRIPTION_ID":"11111111-1111-1111-1111-111111111111","AZURE_TENANT_ID":"22222222-2222-2222-2222-222222222222"}
JSON
  cat >"$TOOLS/azd" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf 'azd %s\n' "$*" >>"$TOOL_LOG"
case "$*" in
  'env get-values') jq -r 'to_entries[] | "\(.key)=\(.value | tojson)"' "$AZD_STATE" ;;
  'env set '*)
    [[ "${FAIL_SAVE_REFERENCE:-}" != true || "$3" != POSTGRES_ADMIN_PASSWORD || -z "$4" ]] || exit 7
    jq --arg key "$3" --arg value "$4" '.[$key]=$value' "$AZD_STATE" >"$AZD_STATE.next"
    mv "$AZD_STATE.next" "$AZD_STATE" ;;
  'env get-value KEY_VAULT_NAME') jq -r .KEY_VAULT_NAME "$AZD_STATE" ;;
  'provision --no-prompt')
    printf 'provision phase=%s\n' "$PROVISION_POSTGRES" >>"$TOOL_LOG"
    printf 'postgres params=%s,%s,%s secret=%s\n' "$POSTGRES_VERSION" "$POSTGRES_SKU_NAME" "$POSTGRES_SKU_TIER" "${POSTGRES_ADMIN_PASSWORD:+present}" >>"$TOOL_LOG"
    [[ "${FAIL_PROVISION:-}" != true ]] || exit 7
    jq '.KEY_VAULT_NAME="kv-fixture"' "$AZD_STATE" >"$AZD_STATE.next"
    mv "$AZD_STATE.next" "$AZD_STATE" ;;
  *) exit 9 ;;
esac
STUB
  cat >"$TOOLS/az" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf 'az %s\n' "$*" >>"$TOOL_LOG"
case "$*" in
  'account show '*)
    printf '{"id":"11111111-1111-1111-1111-111111111111","tenantId":"22222222-2222-2222-2222-222222222222","state":"Enabled"}\n' ;;
  'bicep build '*) printf '{}\n' ;;
  'bicep version') printf 'Bicep fixture\n' ;;
  'keyvault secret list '*)
    [[ "${FAIL_METADATA:-}" != true ]] || exit 7
    if [[ -f "$VAULT_SECRET" ]]; then printf '[{"name":"postgres-admin-password","attributes":{"enabled":true}}]\n'
    else printf '[]\n'; fi ;;
  'keyvault secret set '*)
    while (( $# )); do
      if [[ "$1" == --file ]]; then
        [[ "$(stat -c %a "$2")" == 600 ]]
        cp "$2" "$VAULT_SECRET"
        break
      fi
      shift
    done ;;
  *) exit 9 ;;
esac
STUB
}

@test "provision applies defaults and orders dependencies secret storage and PostgreSQL internally" {
  run "$CLI" provision --yes --no-progress
  [ "$status" -eq 0 ]
  [[ "$output" == *'not a working application deployment'* ]]
  jq -e '.AZURE_LOCATION == "westeurope" and .AKS_KUBERNETES_VERSION == "1.36" and
    .PROVISION_POSTGRES == "true" and
    .POSTGRES_ADMIN_PASSWORD == "akvs://11111111-1111-1111-1111-111111111111/kv-fixture/postgres-admin-password"' "$AZD_STATE"
  [ "$(grep '^provision phase=' "$TOOL_LOG")" = "$(printf 'provision phase=false\nprovision phase=true')" ]
  awk '/phase=false/ { core=NR } /az keyvault secret set/ { secret=NR } /phase=true/ { pg=NR }
    END { exit !(core && core < secret && secret < pg) }' "$TOOL_LOG"
  [ -s "$VAULT_SECRET" ]
  [[ "$(cat "$VAULT_SECRET")" == Az9!* ]]
  ! grep -Fq "$(cat "$VAULT_SECRET")" "$TOOL_LOG" "$AZD_STATE"
  [[ "$output" != *"$(cat "$VAULT_SECRET")"* ]]
  secret_file=$(sed -n 's/.*--file \([^ ]*\).*/\1/p' "$TOOL_LOG")
  [ ! -e "$secret_file" ]

  cp "$VAULT_SECRET" "$TEST_ROOT/original-secret"
  : >"$TOOL_LOG"
  run "$CLI" provision --yes --no-progress --postgres-sku-name Standard_D4s_v3
  [ "$status" -eq 0 ]
  cmp "$VAULT_SECRET" "$TEST_ROOT/original-secret"
  ! grep -q 'keyvault secret set\|phase=false' "$TOOL_LOG"
  [ "$(grep -c '^provision phase=true$' "$TOOL_LOG")" -eq 1 ]
  jq -e '.POSTGRES_SKU_NAME == "Standard_D4s_v3"' "$AZD_STATE"
}

@test "skip-postgres provisions only core without generating a secret" {
  jq '.POSTGRES_VERSION="bad" | .POSTGRES_SKU_NAME="bad/sku" | .POSTGRES_SKU_TIER="bad" |
    .POSTGRES_ADMIN_PASSWORD="akvs://11111111-1111-1111-1111-111111111111/vault/key"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  run "$CLI" provision --yes --skip-postgres
  [ "$status" -eq 0 ]
  [ "$(grep '^provision phase=' "$TOOL_LOG")" = 'provision phase=false' ]
  grep -q '^postgres params=16,Standard_D2s_v3,GeneralPurpose secret=$' "$TOOL_LOG"
  jq -e '.POSTGRES_VERSION == "bad" and .POSTGRES_SKU_NAME == "bad/sku" and .POSTGRES_SKU_TIER == "bad" and
    .POSTGRES_ADMIN_PASSWORD == "akvs://11111111-1111-1111-1111-111111111111/vault/key"' "$AZD_STATE"
  ! grep -q 'keyvault secret' "$TOOL_LOG"
  [ ! -e "$VAULT_SECRET" ]
}

@test "provision requires confirmation and rejects unsafe configuration before mutations" {
  run "$CLI" provision
  [ "$status" -eq 2 ]
  [[ "$output" == *'--yes to confirm'* ]]
  ! grep -q '^azd env set\|^azd provision' "$TOOL_LOG"
  run "$CLI" provision --yes --location eastus
  [ "$status" -eq 2 ]
  export POSTGRES_ADMIN_PASSWORD='SENSITIVE-password'
  run "$CLI" provision --yes
  [ "$status" -eq 2 ]
  [[ "$output" != *SENSITIVE* ]]
  ! grep -q '^azd env set\|^azd provision' "$TOOL_LOG"
}

@test "[heavy] failed core provisioning and metadata permissions never proceed to PostgreSQL or generate secrets" {
  export FAIL_PROVISION=true
  run "$CLI" provision --yes
  [ "$status" -eq 1 ]
  ! grep -q 'keyvault secret\|phase=true' "$TOOL_LOG"
  unset FAIL_PROVISION
  : >"$TOOL_LOG"
  export FAIL_METADATA=true
  run "$CLI" provision --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *'Key Vault Secrets Officer'* ]]
  [ ! -e "$VAULT_SECRET" ]
  ! grep -q 'keyvault secret set\|phase=true' "$TOOL_LOG"
}

@test "[heavy] retry reuses a stored secret when saving its azd reference previously failed" {
  export FAIL_SAVE_REFERENCE=true
  run "$CLI" provision --yes
  [ "$status" -eq 1 ]
  [ -s "$VAULT_SECRET" ]
  cp "$VAULT_SECRET" "$TEST_ROOT/original-secret"
  unset FAIL_SAVE_REFERENCE
  : >"$TOOL_LOG"
  run "$CLI" provision --yes
  [ "$status" -eq 0 ]
  cmp "$VAULT_SECRET" "$TEST_ROOT/original-secret"
  ! grep -q 'keyvault secret set\|phase=false' "$TOOL_LOG"
}
