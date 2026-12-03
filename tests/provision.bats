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
  'auth token '*)
    payload=$(printf '{"oid":"%s","tid":"22222222-2222-2222-2222-222222222222"}' \
      "${AZD_PRINCIPAL:-33333333-3333-3333-3333-333333333333}" | base64 -w0 | tr '+/' '-_' | tr -d '=')
    printf '{"token":"x.%s.x"}\n' "$payload" ;;
  'env set '*)
    if [[ "${FAIL_SAVE_REFERENCE:-}" == true && "$3" == POSTGRES_ADMIN_PASSWORD && -n "$4" ]]; then
      printf 'PRIVATE-ENV-STDOUT\n'
      printf 'PRIVATE-ENV-STDERR\n' >&2
      exit 7
    fi
    jq --arg key "$3" --arg value "$4" '.[$key]=$value' "$AZD_STATE" >"$AZD_STATE.next"
    mv "$AZD_STATE.next" "$AZD_STATE" ;;
  'env get-value KEY_VAULT_NAME') jq -r .KEY_VAULT_NAME "$AZD_STATE" ;;
  'provision --no-prompt')
    [[ "$AZURE_RESOURCE_GROUP" == rg-fixture && "$AZURE_ENV_NAME" == test ]]
    printf 'provision phase=%s\n' "$PROVISION_POSTGRES" >>"$TOOL_LOG"
    printf 'postgres params=%s,%s,%s secret=%s\n' "$POSTGRES_VERSION" "$POSTGRES_SKU_NAME" "$POSTGRES_SKU_TIER" "${POSTGRES_ADMIN_PASSWORD:+present}" >>"$TOOL_LOG"
    if [[ "${FAIL_PROVISION:-}" == true ]]; then
      printf '%s' "${PROVISION_STDOUT:-}"
      printf '%s' "${PROVISION_STDERR:-}" >&2
      exit 7
    fi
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
  'account get-access-token '*)
    payload=$(printf '{"oid":"33333333-3333-3333-3333-333333333333","tid":"22222222-2222-2222-2222-222222222222"}' | base64 -w0 | tr '+/' '-_' | tr -d '=')
    printf '{"accessToken":"x.%s.x"}\n' "$payload" ;;
  'bicep build '*) printf '{}\n' ;;
  'bicep version') printf 'Bicep fixture\n' ;;
  'deployment group validate '*)
    while (( $# )); do
      if [[ "$1" == --parameters ]]; then cp "${2#@}" "$TEST_ROOT/validated-parameters.json"; break; fi
      shift
    done
    [[ "${FAIL_VALIDATE:-}" != true ]] || exit 7
    if [[ -n "${VALIDATE_RESPONSE+x}" ]]; then printf '%s\n' "$VALIDATE_RESPONSE"
    else printf '{"properties":{"provisioningState":"Succeeded"}}\n'; fi ;;
  'deployment group show '*)
    [[ "${FAIL_DEPLOYED_MODULE:-}" != "$5" ]] || exit 7
    jq -n '{properties:{provisioningState:"Succeeded",outputs:
      (["vnetId","postgresDnsZoneId","postgresDnsLinkId","registryId","vaultId","storageId","workspaceId",
        "clusterIdentityId","kubeletIdentityId","runtimeIdentityId","bootstrapIdentityId",
        "clusterId","serverId","bootstrapAdministratorId"] | map({key:.,value:{value:
          ("/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.Example/resources/" + .)}}) | from_entries)}}' ;;
  'resource show '*)
    jq -n --arg id "$4" --arg state "${RESOURCE_STATE:-Succeeded}" '{id:$id,properties:{provisioningState:$state}}' ;;
  'group exists '*)
    if [[ -f "$TEST_ROOT/deleted" && "${DELETE_INCOMPLETE:-}" != true ]]; then printf 'false\n'
    else printf 'true\n'; fi ;;
  'group delete '*)
    [[ "${FAIL_DELETE:-}" != true ]] || exit 7
    touch "$TEST_ROOT/deleted" ;;
  'keyvault list-deleted '*)
    [[ -f "$TEST_ROOT/deleted" ]] || exit 8
    printf '%s\n' "${DELETED_VAULTS:-[]}" ;;
  'keyvault purge '*) [[ "${FAIL_PURGE:-}" != true ]] ;;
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
  export AZURE_RESOURCE_GROUP=rg-stale AZURE_SUBSCRIPTION_ID=stale AZURE_TENANT_ID=stale
  run "$CLI" provision --yes --no-progress
  [ "$status" -eq 0 ]
  [[ "$output" == *'not a working application deployment'* ]]
  jq -e '.AZURE_LOCATION == "westeurope" and .AKS_KUBERNETES_VERSION == "1.36" and
    .PROVISION_POSTGRES == "true" and
    .POSTGRES_ADMIN_PASSWORD == "akvs://11111111-1111-1111-1111-111111111111/kv-fixture/postgres-admin-password"' "$AZD_STATE"
  [ "$(grep '^provision phase=' "$TOOL_LOG")" = "$(printf 'provision phase=false\nprovision phase=true')" ]
  awk '/az deployment group validate/ { validate=NR } /azd env set AZURE_LOCATION/ { save=NR }
    /phase=false/ { core=NR } /az keyvault secret set/ { secret=NR } /phase=true/ { pg=NR }
    END { exit !(validate && validate < save && save < core && core < secret && secret < pg) }' "$TOOL_LOG"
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

@test "validate uses effective settings and does not mutate Azure or the selected environment" {
  cp "$AZD_STATE" "$TEST_ROOT/before.json"
  run "$CLI" validate --location northeurope --postgres-sku-name Standard_D4s_v3
  [ "$status" -eq 0 ]
  [[ "$output" == *'No resources or azd settings were changed'* ]]
  cmp "$AZD_STATE" "$TEST_ROOT/before.json"
  jq -e '.parameters | .location.value == "northeurope" and
    .postgresSkuName.value == "Standard_D4s_v3" and .provisionPostgres.value == "true" and
    .postgresAdminPassword.value == "PreviewOnly123!NotARealPassword"' "$TEST_ROOT/validated-parameters.json"
  ! grep -q '^azd env set\|^azd provision\|^az keyvault secret\|^az group delete' "$TOOL_LOG"
}

@test "failed azd provisioning shows native stdout and stderr and stops the lifecycle" {
  export FAIL_PROVISION=true
  export PROVISION_STDOUT='Deployment failed: dependency deployment did not complete.'
  export PROVISION_STDERR='ERROR: AuthorizationFailed: missing roleAssignments/write permission.'
  run "$CLI" provision --yes --no-progress
  [ "$status" -eq 1 ]
  [[ "$output" == *"$PROVISION_STDOUT"* && "$output" == *"$PROVISION_STDERR"* ]]
  [[ "$output" == *'azd exited with code 7'* && "$output" == *'No further lifecycle steps were attempted'* ]]
  [ "$(grep '^provision phase=' "$TOOL_LOG")" = 'provision phase=false' ]
  ! grep -q 'keyvault secret\|deployment group show' "$TOOL_LOG"
  [ ! -e "$VAULT_SECRET" ]

  jq '.KEY_VAULT_NAME="kv-fixture" |
    .POSTGRES_ADMIN_PASSWORD="akvs://11111111-1111-1111-1111-111111111111/kv-fixture/postgres-admin-password"' \
    "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  : >"$TOOL_LOG"
  run "$CLI" provision --yes --no-progress
  [ "$status" -eq 1 ]
  [[ "$output" == *"$PROVISION_STDOUT"* && "$output" == *"$PROVISION_STDERR"* ]]
  [ "$(grep '^provision phase=' "$TOOL_LOG")" = 'provision phase=true' ]
  ! grep -q 'keyvault secret\|deployment group show' "$TOOL_LOG"
  [[ "$output" != *'Infrastructure provisioning completed'* ]]
}

@test "validation failures and mismatched identities stop provisioning before any mutations" {
  export FAIL_VALIDATE=true
  run "$CLI" provision --yes
  [ "$status" -eq 1 ]
  ! grep -q '^azd env set\|^azd provision\|^az keyvault secret' "$TOOL_LOG"
  unset FAIL_VALIDATE
  export VALIDATE_RESPONSE='{"error":{"code":"InvalidTemplate"}}'
  run "$CLI" provision --yes
  [ "$status" -eq 1 ]
  ! grep -q '^azd env set\|^azd provision\|^az keyvault secret' "$TOOL_LOG"
  unset VALIDATE_RESPONSE
  export AZD_PRINCIPAL=44444444-4444-4444-4444-444444444444
  run "$CLI" provision --yes
  [ "$status" -eq 2 ]
  [[ "$output" == *'matching Azure CLI and azd deployment identities'* ]]
  ! grep -q '^azd env set\|^azd provision\|^az keyvault secret' "$TOOL_LOG"
}

@test "deployed validation checks live resources and rejects failed provisioning state" {
  jq '.PROVISION_POSTGRES="false"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  run "$CLI" validate --deployed
  [ "$status" -eq 0 ]
  [[ "$output" == *'Deployed infrastructure resources exist'* ]]
  [ "$(grep -c '^az resource show' "$TOOL_LOG")" -eq 12 ]
  ! grep -q '^az deployment group show --name postgres\|^azd env set\|^azd provision' "$TOOL_LOG"
  export RESOURCE_STATE=Failed
  run "$CLI" validate --deployed
  [ "$status" -eq 1 ]
  [[ "$output" == *'not successfully provisioned'* ]]
}

@test "deprovision prompt binds typed consent to the target loaded by the shell" {
  export AZETHEL_TUI_SOCKET=fixture AZETHEL_TUI_BINARY="$TOOLS/prompt"
  cat >"$AZETHEL_TUI_BINARY" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == --prompt && "$2" == input && "$4" == *'rg-fixture ('* ]] || exit 7
printf '%s\n' "${CONFIRM_GROUP:-wrong-group}"
STUB
  chmod +x "$AZETHEL_TUI_BINARY"
  run "$CLI" deprovision
  [ "$status" -eq 2 ]
  [[ "$output" == *'confirmation did not match'* ]]
  ! grep -q '^az group delete\|^azd env set' "$TOOL_LOG"
  export CONFIRM_GROUP=rg-fixture
  run "$CLI" deprovision
  [ "$status" -eq 0 ]
  [ -f "$TEST_ROOT/deleted" ]
}

@test "provision does not report completion when deployed resource verification fails" {
  export FAIL_DEPLOYED_MODULE=aks
  run "$CLI" provision --yes --skip-postgres
  [ "$status" -eq 1 ]
  [[ "$output" != *'Infrastructure provisioning completed'* ]]
  [[ "$output" == *'Checking the completed aks deployment failed'* ]]
}

@test "deprovision requires consent, verifies deletion, clears outputs and preserves settings" {
  jq '.KEY_VAULT_NAME="kv-fixture" | .POSTGRES_ADMIN_PASSWORD="akvs://old-reference" |
    .AZURE_LOCATION="northeurope" | .AKS_CLUSTER_NAME="aks-fixture"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  run "$CLI" deprovision
  [ "$status" -eq 2 ]
  ! grep -q '^az group delete\|^azd env set' "$TOOL_LOG"
  run "$CLI" deprovision --yes
  [ "$status" -eq 0 ]
  grep -q '^az group delete --name rg-fixture --subscription 11111111-1111-1111-1111-111111111111 --yes --only-show-errors$' "$TOOL_LOG"
  awk '/az group delete/ { delete_line=NR } /az group exists/ { verify=NR }
    /azd env set/ && !first { first=NR } END { exit !(delete_line < verify && verify < first) }' "$TOOL_LOG"
  jq -e '.AZURE_ENV_NAME == "test" and .AZURE_RESOURCE_GROUP == "rg-fixture" and
    .AZURE_LOCATION == "northeurope" and .KEY_VAULT_NAME == "" and
    .POSTGRES_ADMIN_PASSWORD == "" and .AKS_CLUSTER_NAME == ""' "$AZD_STATE"
  ! grep -q 'purge\|list-deleted\|azd down' "$TOOL_LOG"
  : >"$TOOL_LOG"
  run "$CLI" deprovision --yes
  [ "$status" -eq 0 ]
  ! grep -q '^az group delete' "$TOOL_LOG"
}

@test "purge waits for group deletion and only purges unprotected vaults from the selected deployment" {
  export DELETED_VAULTS
  DELETED_VAULTS=$(jq -cn '
    def vault($name; $group; $env; $project; $protected):
      {name:$name,properties:{vaultId:("/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/" + $group +
         "/providers/Microsoft.KeyVault/vaults/" + $name),location:"northeurope",
         tags:{environment:$env,project:$project},purgeProtectionEnabled:$protected}};
    [vault("kv-purge";"rg-fixture";"test";"azethel";false),
     vault("kv-protected";"rg-fixture";"test";"azethel";true),
     vault("kv-other-group";"rg-other";"test";"azethel";false),
     vault("kv-other-env";"rg-fixture";"other";"azethel";false),
     vault("kv-unrelated";"rg-fixture";"test";"other";false)]')
  run "$CLI" deprovision --purge
  [ "$status" -eq 2 ]
  ! grep -q 'group delete\|list-deleted\|keyvault purge' "$TOOL_LOG"
  run "$CLI" deprovision --purge --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *'kv-protected remains soft-deleted'* && "$output" == *'Purged Key Vault kv-purge'* ]]
  [ "$(grep '^az keyvault purge' "$TOOL_LOG")" = \
    'az keyvault purge --name kv-purge --location northeurope --subscription 11111111-1111-1111-1111-111111111111 --output none --only-show-errors' ]
  awk '/az group exists/ { verify=NR } /az keyvault list-deleted/ { list=NR } /az keyvault purge/ { purge=NR }
    END { exit !(verify && verify < list && list < purge) }' "$TOOL_LOG"
}

@test "purge can retry with the group already absent and fails closed on unknown protection state" {
  touch "$TEST_ROOT/deleted"
  export DELETED_VAULTS='[{"name":"kv-fixture","properties":{"vaultId":"/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.KeyVault/vaults/kv-fixture","location":"westeurope","tags":{"project":"azethel","environment":"test"}}}]'
  run "$CLI" deprovision --purge --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *'no vaults were purged'* ]]
  ! grep -q 'group delete\|keyvault purge' "$TOOL_LOG"
  DELETED_VAULTS=$(jq -c '.[0].properties.purgeProtectionEnabled=false' <<<"$DELETED_VAULTS")
  run "$CLI" deprovision --purge --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *'Purged Key Vault kv-fixture'* ]]
}

@test "failed or incomplete deletion retains deployment outputs and reports failure" {
  cp "$AZD_STATE" "$TEST_ROOT/before.json"
  export FAIL_DELETE=true
  run "$CLI" deprovision --yes
  [ "$status" -eq 1 ]
  cmp "$AZD_STATE" "$TEST_ROOT/before.json"
  ! grep -q '^azd env set' "$TOOL_LOG"
  unset FAIL_DELETE
  export DELETE_INCOMPLETE=true
  run "$CLI" deprovision --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *'deletion is not complete'* ]]
  cmp "$AZD_STATE" "$TEST_ROOT/before.json"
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
  [[ "$output" != *PRIVATE-ENV-STDOUT* && "$output" != *PRIVATE-ENV-STDERR* ]]
  [ -s "$VAULT_SECRET" ]
  cp "$VAULT_SECRET" "$TEST_ROOT/original-secret"
  unset FAIL_SAVE_REFERENCE
  : >"$TOOL_LOG"
  run "$CLI" provision --yes
  [ "$status" -eq 0 ]
  cmp "$VAULT_SECRET" "$TEST_ROOT/original-secret"
  ! grep -q 'keyvault secret set\|phase=false' "$TOOL_LOG"
}
