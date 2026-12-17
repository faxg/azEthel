#!/usr/bin/env bats
load test_helper

setup() {
  setup_cli
  export AZD_STATE="$TEST_ROOT/environment.json" VAULT_SECRET="$TEST_ROOT/vault-secret"
  export AI_VAULT_SECRET="$TEST_ROOT/ai-vault-secret" ROLE_ASSIGNED="$TEST_ROOT/role-assigned"
  cat >"$AZD_STATE" <<'JSON'
{"AZURE_ENV_NAME":"test","AZURE_RESOURCE_GROUP":"rg-fixture","AZURE_SUBSCRIPTION_ID":"11111111-1111-1111-1111-111111111111","AZURE_TENANT_ID":"22222222-2222-2222-2222-222222222222"}
JSON
  export REGISTERED_PROVIDERS
  REGISTERED_PROVIDERS=$(jq -nc '["Microsoft.Authorization","Microsoft.Compute","Microsoft.ContainerRegistry",
    "Microsoft.ContainerService","Microsoft.CognitiveServices","Microsoft.DBforPostgreSQL",
    "Microsoft.Insights","Microsoft.KeyVault","Microsoft.ManagedIdentity","Microsoft.Network",
    "Microsoft.OperationalInsights","Microsoft.PolicyInsights","Microsoft.Storage"] |
    map({namespace:.,registrationState:"Registered"})')
  export PROVIDERS_RESPONSE="$REGISTERED_PROVIDERS"
  export NODE_RESPONSES="$BATS_TEST_DIRNAME/fixtures/diagnose/azure.json"
  cat >"$TOOLS/azd" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf 'azd %s\n' "$*" >>"$TOOL_LOG"
if [[ "$1" == --cwd ]]; then [[ "$2" == "$TEST_ROOT" ]] || exit 8; shift 2; fi
case "$*" in
  'env list '*)
    jq -c '[.AZURE_ENV_NAME | select(. != null) | {Name:.,IsDefault:true}]' "$AZD_STATE" ;;
  'env get-values --environment '*)
    jq -er --arg name "$4" 'select(.AZURE_ENV_NAME == $name) | to_entries[] | "\(.key)=\(.value | tojson)"' "$AZD_STATE" ;;
  'env new '*)
    jq --arg name "$3" --arg region "$7" '.AZURE_ENV_NAME=$name | .AZURE_LOCATION=$region' "$AZD_STATE" >"$AZD_STATE.next"
    mv "$AZD_STATE.next" "$AZD_STATE" ;;
  'env select '*)
    jq -e --arg name "$3" '.AZURE_ENV_NAME == $name' "$AZD_STATE" >/dev/null ;;
  'env set '*--environment*)
    [[ "${FAIL_SAVE_TARGET:-}" != true ]] || exit 7
    shift 2
    assignments=()
    while [[ "$1" != --environment ]]; do assignments+=("$1"); shift; done
    [[ "$2" == "$(jq -r .AZURE_ENV_NAME "$AZD_STATE")" ]]
    jq -n --slurpfile state "$AZD_STATE" --args \
      '$state[0] + ($ARGS.positional | map(capture("^(?<key>[^=]+)=(?<value>.*)$")) | from_entries)' \
      "${assignments[@]}" >"$AZD_STATE.next"
    mv "$AZD_STATE.next" "$AZD_STATE" ;;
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
  'env get-value AI_ACCOUNT_NAME') printf 'ai-fixture\n' ;;
  'provision --no-prompt')
    [[ "$AZURE_RESOURCE_GROUP" == "${EXPECTED_GROUP:-$(jq -r .AZURE_RESOURCE_GROUP "$AZD_STATE")}" && "$AZURE_ENV_NAME" == test ]]
    PROVISION_POSTGRES=$(jq -er '.PROVISION_POSTGRES' "$AZD_STATE")
    PROVISION_BOOTSTRAP_ONLY=$(jq -r '.PROVISION_BOOTSTRAP_ONLY // "false"' "$AZD_STATE")
    printf 'cluster admin principal=%s\n' "$AZURE_PRINCIPAL_ID" >>"$TOOL_LOG"
    printf 'cluster admin override=%s\n' "$AKS_CLUSTER_ADMIN_PRINCIPAL_ID" >>"$TOOL_LOG"
    printf 'managed HTTPS=%s\n' "$ENABLE_MANAGED_HTTPS" >>"$TOOL_LOG"
    if [[ -n "${PROVISION_DELAY:-}" ]]; then sleep "$PROVISION_DELAY"; fi
    printf 'provision bootstrap=%s phase=%s\n' "$PROVISION_BOOTSTRAP_ONLY" "$PROVISION_POSTGRES" >>"$TOOL_LOG"
    printf 'provision phase=%s\n' "$PROVISION_POSTGRES" >>"$TOOL_LOG"
    printf 'postgres params=%s,%s,%s secret=%s\n' "$POSTGRES_VERSION" "$POSTGRES_SKU_NAME" "$POSTGRES_SKU_TIER" "${POSTGRES_ADMIN_PASSWORD:+present}" >>"$TOOL_LOG"
    if [[ -n "${TRANSIENT_PROVISION_FAILURES:-}" ]]; then
      count=0
      [[ ! -f "$TEST_ROOT/provision-attempts" ]] || read -r count <"$TEST_ROOT/provision-attempts"
      printf '%s\n' "$((count + 1))" >"$TEST_ROOT/provision-attempts"
      if (( count < TRANSIENT_PROVISION_FAILURES )); then
        printf '%s\n' "${PROVISION_STDOUT:-}"
        printf '%s\n' "${PROVISION_STDERR:-RequestConflict: another operation is in progress}" >&2
        exit 7
      fi
    fi
    if [[ "${FAIL_PROVISION:-}" == true ]]; then
      printf '%s' "${PROVISION_STDOUT:-}"
      printf '%s' "${PROVISION_STDERR:-}" >&2
      exit 7
    fi
    if [[ "${OMIT_AZD_OUTPUTS:-}" != true ]]; then
      jq --arg boot "$PROVISION_BOOTSTRAP_ONLY" --arg pg "$PROVISION_POSTGRES" \
        --arg project_id "${FOUNDRY_PROJECT_ID:-/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.Example/resources/foundryProjectId}" \
        --arg omit_pg "${OMIT_POSTGRES_OUTPUTS:-false}" '
        . + {
          ACR_NAME: "acrfixture",
          ACR_LOGIN_SERVER: "acrfixture.azurecr.io",
          KEY_VAULT_NAME: "kv-fixture",
          KEY_VAULT_ID: "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.Example/resources/vaultId",
          STORAGE_ACCOUNT_NAME: "stfixture",
          DOCUMENT_CONTAINER_NAME: "documents"
        } + (if $boot == "true" then {} else {
          AKS_CLUSTER_NAME: "aks-fixture",
          AKS_CLUSTER_ID: "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.Example/resources/clusterId",
          RUNTIME_IDENTITY_CLIENT_ID: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
          BOOTSTRAP_IDENTITY_CLIENT_ID: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
          AI_ACCOUNT_ID: "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.Example/resources/foundryAccountId",
          AI_ACCOUNT_NAME: "ai-fixture",
          AI_ACCOUNT_ENDPOINT: "https://ai-fixture.openai.azure.com/",
          AI_PROJECT_ID: $project_id,
          AI_PROJECT_NAME: "ethel",
          AI_EMBEDDING_DEPLOYMENT_NAME: "ethel-embedding",
          AI_INFERENCE_DEPLOYMENT_NAME: "ethel-reasoning",
          AI_PRIVATE_ENDPOINT_ID: "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.Example/resources/privateEndpointId"
        } + (if $pg == "true" and $omit_pg != "true" then {
          POSTGRES_SERVER_NAME: "pg-fixture",
          POSTGRES_FQDN: "pg-fixture.postgres.database.azure.com"
        } else {} end) end)
      ' "$AZD_STATE" >"$AZD_STATE.next"
      mv "$AZD_STATE.next" "$AZD_STATE"
    fi ;;
  *) exit 9 ;;
esac
STUB
  cat >"$TOOLS/az" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf 'az %s\n' "$*" >>"$TOOL_LOG"
case "$*" in
  'account list '*)
    printf '%s\n' '[{"id":"55555555-5555-5555-5555-555555555555","tenantId":"66666666-6666-6666-6666-666666666666","name":"Other","state":"Enabled"},{"id":"11111111-1111-1111-1111-111111111111","tenantId":"22222222-2222-2222-2222-222222222222","name":"Fixture","state":"Enabled"}]' ;;
  'account set --subscription 11111111-1111-1111-1111-111111111111') ;;
  'account show '*)
    printf '{"id":"11111111-1111-1111-1111-111111111111","tenantId":"22222222-2222-2222-2222-222222222222","state":"Enabled","user":{"name":"fixture","type":"%s"}}\n' "${ACCOUNT_TYPE:-user}" ;;
  'account get-access-token '*)
    payload=$(printf '{"oid":"33333333-3333-3333-3333-333333333333","tid":"22222222-2222-2222-2222-222222222222"}' | base64 -w0 | tr '+/' '-_' | tr -d '=')
    printf '{"accessToken":"x.%s.x"}\n' "$payload" ;;
  'provider list '*)
    if [[ "${FAIL_PROVIDERS:-}" == true ]]; then printf 'PRIVATE-PROVIDER-ERROR\n' >&2; exit 7; fi
    printf '%s\n' "$PROVIDERS_RESPONSE" ;;
  'role assignment list --scope '*)
    if [[ "${ROLE_ASSIGNMENT_PRESENT:-false}" == true ]]; then
      jq -n --arg scope "$5" \
        '[{id:($scope + "/providers/Microsoft.Authorization/roleAssignments/aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"),
          scope:$scope,principalId:"33333333-3333-3333-3333-333333333333",
          roleDefinitionId:"/subscriptions/11111111-1111-1111-1111-111111111111/providers/Microsoft.Authorization/roleDefinitions/53ca6127-db72-4b80-b1b0-d745d6d5456d"}]'
    else printf '[]\n'; fi ;;
  'role assignment delete --ids '*)
    [[ "${FAIL_FOUNDRY_ROLE_DELETE:-}" != true ]] || exit 7
    touch "$TEST_ROOT/foundry-user-role-removed" ;;
  'provider register '*)
    [[ "${FAIL_PROVIDER_REGISTER:-}" != "$4" ]] || exit 7 ;;
  'provider show '*)
    jq -n --arg namespace "$4" --arg state "${PROVIDER_SHOW_STATE:-Registered}" \
      '{namespace:$namespace,registrationState:$state}' ;;
  'feature show --namespace Microsoft.ContainerService --name DefaultDomainPreview --subscription '*)
    if [[ -f "$TEST_ROOT/default-domain-registered" ]]; then printf 'Registered\n'
    else printf '%s\n' "${FEATURE_STATE:-Registered}"; fi ;;
  'feature register --namespace Microsoft.ContainerService --name DefaultDomainPreview --subscription '*)
    [[ "${FAIL_FEATURE_REGISTER:-}" != true ]] || exit 7
    touch "$TEST_ROOT/default-domain-registered" ;;
  'bicep build '*) printf '{}\n' ;;
  'bicep version') printf 'Bicep fixture\n' ;;
  'aks get-versions '*) jq -c .aks "$NODE_RESPONSES" ;;
  'postgres flexible-server list-skus '*)
    if [[ "${FAIL_POSTGRES_SKU:-}" == true ]]; then printf '[]\n'
    else jq -c '.postgres + [{name:"Standard_D4s_v3",tier:"GeneralPurpose"}]' "$NODE_RESPONSES"; fi ;;
  'postgres flexible-server parameter show '*)
    [[ "${FAIL_POSTGRES_EXTENSION_READ:-}" != true ]] || exit 7
    extensions='hstore,vector'
    [[ ! -f "$TEST_ROOT/postgres-extensions" ]] || extensions=$(<"$TEST_ROOT/postgres-extensions")
    jq -n --arg value "$extensions" '{value:$value,allowedValues:"hstore,uuid-ossp,vector,pg_trgm",isConfigPendingRestart:false}' ;;
  'postgres flexible-server parameter set '*)
    [[ "${FAIL_POSTGRES_EXTENSION_SET:-}" != true ]] || exit 7
    while (( $# )); do
      if [[ "$1" == --value ]]; then printf '%s' "$2" >"$TEST_ROOT/postgres-extensions"; break; fi
      shift
    done ;;
  'aks show '*)
    [[ "${FAIL_AKS_INGRESS_READ:-}" != true ]] || exit 7
    jq -n --arg style "${AKS_INGRESS_STYLE:-cli}" --arg mode "${AKS_ISTIO_MODE:-Enabled}" '
      {properties:{provisioningState:"Succeeded"},
      ingressProfile:{gatewayApi:{installation:"Standard"},
        webAppRouting:{enabled:true,defaultDomain:{enabled:true},
          nginx:{defaultIngressControllerType:"None"},
          gatewayApiImplementations:{appRoutingIstio:{mode:$mode}}}}} |
      if $style == "arm" then
        .ingressProfile.gatewayAPI = .ingressProfile.gatewayApi |
        del(.ingressProfile.gatewayApi) |
        .ingressProfile.webAppRouting.gatewayAPIImplementations = .ingressProfile.webAppRouting.gatewayApiImplementations |
        del(.ingressProfile.webAppRouting.gatewayApiImplementations)
      else . end' ;;
  'rest '*) printf '{"value":[{"actions":["*"],"notActions":[]}]}\n' ;;
  'group show '*)
    if [[ "${GROUP_SHOW_NOT_FOUND:-}" == true ]]; then
      printf "ERROR: (ResourceGroupNotFound) Resource group '%s' could not be found.\n" "$4" >&2
      exit 3
    fi
    jq -n --arg state "${GROUP_STATE:-Succeeded}" '{properties:{provisioningState:$state}}' ;;
  'group list '*)
    if [[ -n "${GROUPS_RESPONSE+x}" ]]; then printf '%s\n' "$GROUPS_RESPONSE"
    else printf '%s\n' '[{"name":"rg-other"},{"name":"rg-fixture"}]'; fi ;;
  'vm list-skus '*)
    if [[ -n "${RESTRICT_REGION:-}" && "$*" == *"--location $RESTRICT_REGION "* ]]; then
      jq -c '.skus | map(.restrictions=[{type:"Location"}])' "$NODE_RESPONSES"
    else jq -c .skus "$NODE_RESPONSES"; fi ;;
  'vm list-usage '*)
    [[ "${FAIL_USAGE:-}" != true ]] || exit 7
    if [[ -n "${USAGE_RESPONSE:-}" ]]; then printf '%s\n' "$USAGE_RESPONSE"
    else jq -c .usage "$NODE_RESPONSES"; fi ;;
  'deployment group validate '*)
    while (( $# )); do
      if [[ "$1" == --parameters ]]; then cp "${2#@}" "$TEST_ROOT/validated-parameters.json"; break; fi
      shift
    done
    [[ "${FAIL_VALIDATE:-}" != true ]] || exit 7
    if [[ -n "${VALIDATE_RESPONSE+x}" ]]; then printf '%s\n' "$VALIDATE_RESPONSE"
    else printf '{"properties":{"provisioningState":"Succeeded"}}\n'; fi ;;
  'deployment group list '*)
    if [[ -n "${ACTIVE_DEPLOYMENTS_COUNT:-}" ]]; then
      count=0
      [[ ! -f "$TEST_ROOT/active-deployment-polls" ]] || read -r count <"$TEST_ROOT/active-deployment-polls"
      printf '%s\n' "$((count + 1))" >"$TEST_ROOT/active-deployment-polls"
      if (( count < ACTIVE_DEPLOYMENTS_COUNT )); then
        printf '%s\n' "${ACTIVE_DEPLOYMENTS:-[\"aks\",\"postgres\"]}"
      else
        printf '[]\n'
      fi
    else
      printf '%s\n' "${ACTIVE_DEPLOYMENTS:-[]}"
    fi ;;
  'deployment group show '*)
    [[ "${FAIL_DEPLOYED_MODULE:-}" != "$5" ]] || exit 7
    principal="${AKS_CLUSTER_ADMIN_PRINCIPAL_ID:-${AZURE_PRINCIPAL_ID:-33333333-3333-3333-3333-333333333333}}"
    jq -n --arg principal "${DEPLOYED_ADMIN_PRINCIPAL_ID:-${principal,,}}" \
      --arg postgres "$(jq -r '.PROVISION_POSTGRES' "$AZD_STATE")" \
      --arg missing_output "${MISSING_MODULE_OUTPUT:-}" '{properties:{provisioningState:"Succeeded",outputs:(
      (["vnetId","postgresDnsZoneId","postgresDnsLinkId","registryId","vaultId","storageId","workspaceId",
        "clusterIdentityId","kubeletIdentityId","runtimeIdentityId","bootstrapIdentityId",
        "clusterId","serverId","bootstrapAdministratorId","foundryAccountId","foundryProjectId",
        "embeddingDeploymentId","inferenceDeploymentId","privateEndpointId","privateDnsZoneGroupId"] | map({key:.,value:{value:
          (if $postgres == "false" and startswith("postgresDns") then "" else
            "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.Example/resources/" + . end)}}) | from_entries)
        + {registryName:{value:"acrfixture"},registryLoginServer:{value:"acrfixture.azurecr.io"},
          vaultName:{value:"kv-fixture"},storageName:{value:"stfixture"},documentContainerName:{value:"documents"},
          runtimeIdentityClientId:{value:"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"},
          bootstrapIdentityClientId:{value:"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"},
          clusterName:{value:"aks-fixture"},
          foundryAccountName:{value:"ai-fixture"},foundryAccountEndpoint:{value:"https://ai-fixture.openai.azure.com/"},
          foundryProjectName:{value:"ethel"},embeddingDeploymentName:{value:"ethel-embedding"},
          inferenceDeploymentName:{value:"ethel-reasoning"},
          serverName:{value:"pg-fixture"},fqdn:{value:"pg-fixture.postgres.database.azure.com"},
          clusterAdminPrincipalId:{value:$principal},
          privateDnsZoneIds:{value:["/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.Network/privateDnsZones/privatelink.openai.azure.com"]},
          privateDnsLinkIds:{value:["/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.Network/privateDnsZones/privatelink.openai.azure.com/virtualNetworkLinks/aks-network"]}}
        | if $missing_output != "" then del(.[$missing_output]) else . end)}}' ;;
  'resource show '*)
    jq -n --arg id "$4" --arg state "${RESOURCE_STATE:-Succeeded}" '{id:$id,properties:{provisioningState:$state}}' ;;
  'group exists '*)
    [[ "${FAIL_GROUP_EXISTS:-}" != true ]] || exit 7
    if [[ -n "${GROUP_EXISTS_RESPONSE+x}" ]]; then printf '%s\n' "$GROUP_EXISTS_RESPONSE"
    elif [[ -f "$TEST_ROOT/created-group" && "$(cat "$TEST_ROOT/created-group")" == "$4" && ! -f "$TEST_ROOT/deleted" ]]; then printf 'true\n'
    elif [[ "${GROUP_MISSING:-}" == true && ! -f "$TEST_ROOT/created" ]] ||
       [[ -f "$TEST_ROOT/deleted" && "${DELETE_INCOMPLETE:-}" != true ]]; then printf 'false\n'
    else printf 'true\n'; fi ;;
  'group create '*)
    [[ "${FAIL_GROUP_CREATE:-}" != true || "${CREATE_BEFORE_FAILURE:-}" == true ]] || exit 7
    touch "$TEST_ROOT/created"
    printf '%s\n' "$4" >"$TEST_ROOT/created-group"
    rm -f "$TEST_ROOT/deleted"
    [[ "${FAIL_GROUP_CREATE:-}" != true ]] ;;
  'group delete '*)
    [[ "${FAIL_DELETE:-}" != true ]] || exit 7
    touch "$TEST_ROOT/deleted" ;;
  'keyvault list-deleted '*)
    [[ "${FAIL_DELETED_QUERY:-}" != true ]] || exit 7
    printf '%s\n' "${DELETED_VAULTS:-[]}" ;;
  'keyvault purge '*) [[ "${FAIL_PURGE:-}" != true ]] ;;
  'keyvault show '*)
    jq -n --arg rbac "${VAULT_RBAC:-true}" --arg group "${VAULT_RESOURCE_GROUP:-$(jq -r '.AZURE_RESOURCE_GROUP' "$AZD_STATE")}" \
      '{id:"/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/\($group)/providers/Microsoft.KeyVault/vaults/kv-fixture",rbac:($rbac=="true")}' ;;
  'role assignment create '*)
    [[ "${FAIL_ROLE_ASSIGNMENT:-}" != true ]] || { printf 'AuthorizationFailed: roleAssignments/write denied\n' >&2; exit 7; }
    touch "$ROLE_ASSIGNED"
    printf '{}\n' ;;
  'keyvault set-policy '*)
    [[ "${FAIL_ACCESS_POLICY:-}" != true ]] || { printf 'AuthorizationFailed: access policy write denied\n' >&2; exit 7; }
    touch "$ROLE_ASSIGNED" ;;
  'cognitiveservices account keys list '*)
    if [[ -n "${TRANSIENT_AI_KEY_FAILURES:-}" ]]; then
      count=0
      [[ ! -f "$TEST_ROOT/ai-key-attempts" ]] || read -r count <"$TEST_ROOT/ai-key-attempts"
      printf '%s\n' "$((count + 1))" >"$TEST_ROOT/ai-key-attempts"
      if (( count < TRANSIENT_AI_KEY_FAILURES )); then
        printf '%s\n' "${AI_KEY_STDERR:-AccountProvisioningStateNotSucceeded: provisioning state is Updating}" >&2
        exit 7
      fi
    fi
    printf '{"key1":"fixture-model-api-key","key2":"unused-model-api-key"}\n' ;;
  'cognitiveservices account list-deleted '*)
    [[ "${FAIL_DELETED_COGNITIVE_QUERY:-}" != true ]] || exit 7
    printf '%s\n' "${DELETED_COGNITIVE_ACCOUNTS:-[]}" ;;
  'cognitiveservices account purge '*) [[ "${FAIL_COGNITIVE_PURGE:-}" != true ]] ;;
  'keyvault secret list '*)
    if [[ "${FAIL_METADATA:-}" == true && ( ! -f "$ROLE_ASSIGNED" ||
      ( "${DELAY_VAULT_GRANT:-}" == true && ! -f "$TEST_ROOT/propagation-checked" ) ) ]]; then
      if [[ -f "$ROLE_ASSIGNED" ]]; then touch "$TEST_ROOT/propagation-checked"; fi
      printf '%s\n' "${METADATA_ERROR:-ForbiddenByRbac: secrets/list permission is missing}" >&2
      exit 7
    fi
    jq -n --arg pg "$([[ -f "$VAULT_SECRET" ]] && printf true || printf false)" \
      --arg ai "$([[ -f "$AI_VAULT_SECRET" ]] && printf true || printf false)" '
      [if $pg == "true" then {name:"postgres-admin-password",attributes:{enabled:true}} else empty end,
       if $ai == "true" then {name:"ai-provider-api-key",attributes:{enabled:true}} else empty end]' ;;
  'keyvault secret show '*)
    if [[ -f "$AI_VAULT_SECRET" ]]; then jq -n --rawfile value "$AI_VAULT_SECRET" '{value:$value}'
    else printf '{}\n'; fi ;;
  'keyvault secret set '*)
    name='' file=''
    while (( $# )); do
      case "$1" in
        --name) name=$2; shift 2 ;;
        --file) file=$2; shift 2 ;;
        *) shift ;;
      esac
    done
    [[ "$(stat -c %a "$file")" == 600 ]]
    if [[ "$name" == ai-provider-api-key ]]; then cp "$file" "$AI_VAULT_SECRET"
    else cp "$file" "$VAULT_SECRET"; fi ;;
  *) exit 9 ;;
esac
STUB
}

setup_target_prompts() {
  export REAL_GUM PROMPT_LOG="$TEST_ROOT/prompts"
  REAL_GUM=$(command -v gum)
  cat >"$TOOLS/gum" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  choose)
    printf '%s\n' "$3" >>"$PROMPT_LOG"
    while [[ "$1" != -- ]]; do shift; done
    shift
    printf 'first option: %s\n' "$1" >>"$PROMPT_LOG"
    printf '%s\n' "${1##*$'\t'}" ;;
  input)
    printf '%s: %s\n' "$3" "$5" >>"$PROMPT_LOG"
    printf '%s\n' "$5" ;;
  confirm)
    printf '%s\n' "$2" >>"$PROMPT_LOG"
    printf 'confirm %s\n' "$2" >>"$TOOL_LOG"
    [[ "${CONFIRM_TARGETS:-true}" == true ]] ;;
  *) exec "$REAL_GUM" "$@" ;;
esac
STUB
  chmod +x "$TOOLS/gum"
}

@test "validate saves an existing group only after confirmation and then reuses it without prompts" {
  setup_target_prompts
  export AZURE_ENV_NAME=stale AZURE_SUBSCRIPTION_ID=55555555-5555-5555-5555-555555555555 AZURE_RESOURCE_GROUP=rg-fixture
  jq 'del(.AZURE_RESOURCE_GROUP)' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  run "$CLI" validate
  [ "$status" -eq 2 ]
  [[ "$output" == *'No resource group is saved'* ]]
  [ ! -e "$PROMPT_LOG" ]

  export CONFIRM_TARGETS=false
  run env TERM=xterm-256color script -qec 'stty cols 100 rows 30; "$CLI" validate --no-progress' /dev/null
  [ "$status" -eq 130 ]
  [[ "$output" == *'No targets were changed'* ]]
  run grep -E 'env (new|set|select)|^az (account set|group create|deployment)' "$TOOL_LOG"
  [ "$status" -eq 1 ]

  export CONFIRM_TARGETS=true
  run env TERM=xterm-256color script -qec 'stty cols 100 rows 30; "$CLI" validate --no-progress' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Azure targets saved.'*'Infrastructure validation passed'* ]]
  grep -Fxq $'first option: rg-fixture\tgroup:rg-fixture' "$PROMPT_LOG"
  ! grep -q 'Select the deployment subscription and tenant\|Select the azd environment' "$PROMPT_LOG"
  jq -e '.AZURE_ENV_NAME == "test" and .AZURE_RESOURCE_GROUP == "rg-fixture" and
    .AZURE_SUBSCRIPTION_ID == "11111111-1111-1111-1111-111111111111"' "$AZD_STATE"
  run grep -E '^az group create|^azd provision' "$TOOL_LOG"
  [ "$status" -eq 1 ]

  : >"$PROMPT_LOG"
  : >"$TOOL_LOG"
  export AZURE_RESOURCE_GROUP=rg-other
  run "$CLI" validate
  [ "$status" -eq 0 ]
  [ ! -s "$PROMPT_LOG" ]
  grep -q '^az deployment group validate .*--resource-group rg-fixture ' "$TOOL_LOG"
  run grep -E 'env (new|set|select)|^az account (list|set)' "$TOOL_LOG"
  [ "$status" -eq 1 ]
}

@test "first-run validation suggests shell targets and never offers to create a resource group" {
  setup_target_prompts
  printf '{}\n' >"$AZD_STATE"
  export AZURE_ENV_NAME=bootstrap AZURE_SUBSCRIPTION_ID=11111111-1111-1111-1111-111111111111 AZURE_RESOURCE_GROUP=rg-fixture
  export GROUPS_RESPONSE='[]'
  run env TERM=xterm-256color script -qec 'stty cols 100 rows 30; "$CLI" validate --no-progress' /dev/null
  [ "$status" -eq 2 ]
  [[ "$output" == *'No existing resource groups were found'* ]]
  run grep -E 'env (get-values|new|set|select)|^az (account set|group create)' "$TOOL_LOG"
  [ "$status" -eq 1 ]

  unset GROUPS_RESPONSE
  run env TERM=xterm-256color script -qec 'stty cols 100 rows 30; "$CLI" validate --location westeurope --no-progress' /dev/null
  [ "$status" -eq 0 ]
  grep -q 'New environment name.*: bootstrap$' "$PROMPT_LOG"
  grep -q 'first option: Fixture' "$PROMPT_LOG"
  jq -e '.AZURE_ENV_NAME == "bootstrap" and .AZURE_RESOURCE_GROUP == "rg-fixture" and
    .AZURE_LOCATION == "swedencentral"' "$AZD_STATE"
  jq -e '.parameters.location.value == "westeurope"' "$TEST_ROOT/validated-parameters.json"
  run grep -E '^az group create|^azd provision' "$TOOL_LOG"
  [ "$status" -eq 1 ]
}

@test "create-or-use creates a missing group with consent and reuses it on repeat without deployment" {
  export GROUP_MISSING=true
  run "$CLI" create-or-use rg-target --location westeurope
  [ "$status" -eq 2 ]
  [[ "$output" == *'or use --yes'* ]]
  [ ! -e "$TOOL_LOG" ]

  run "$CLI" create-or-use rg-target --yes
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = 'Azure targets saved: rg-target (created in swedencentral; azd: test).' ]
  [[ "${lines[1]}" =~ ^Total\ time:\ [0-9]+:[0-5][0-9]$ ]]
  jq -es 'any(.[]; .scope == "azure" and .state == "succeeded")' "$TEST_ROOT"/.azure/changes/*.jsonl
  jq -e '.AZURE_RESOURCE_GROUP == "rg-target"' "$AZD_STATE"
  run "$CLI" create-or-use rg-target --yes --verbose
  [ "$status" -eq 0 ]
  [[ "$output" == *'Resource group: rg-target'*'Azure targets saved: rg-target (reused; azd: test).'*'What changed'*'Change record:'* ]]
  [ "$(grep -c '^az group create ' "$TOOL_LOG")" -eq 1 ]
  grep -q '^az group create --name rg-target --location swedencentral ' "$TOOL_LOG"
  run grep -E '^az deployment|^azd provision' "$TOOL_LOG"
  [ "$status" -eq 1 ]
}

@test "create-or-use fails closed on an ambiguous group result or a forbidden creation region" {
  export GROUP_EXISTS_RESPONSE='true false'
  run "$CLI" create-or-use rg-target --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *'did not confirm whether rg-target exists'* ]]
  unset GROUP_EXISTS_RESPONSE
  export GROUP_MISSING=true
  run "$CLI" create-or-use rg-target --location eastus --yes
  [ "$status" -eq 2 ]
  [[ "$output" == *'permitted EU resource group region'* ]]
  run grep -E '^az group create|^az account set|env (new|set|select)' "$TOOL_LOG"
  [ "$status" -eq 1 ]
  jq -e '.AZURE_RESOURCE_GROUP == "rg-fixture"' "$AZD_STATE"
}

@test "deployment target selection reuses saved and pending groups and fails closed on ambiguous existence" {
  run bash -c '
    set -euo pipefail
    root="$TEST_ROOT"
    source "$root/scripts/runtime.sh"
    source "$root/scripts/commands/provision.sh"
    runtime_init
    verbose=false
    command_name=provision
    subscription=11111111-1111-1111-1111-111111111111
    declare -A env_values=([AZURE_RESOURCE_GROUP]=rg-fixture)
    declare -A settings=([PROJECT_PREFIX]=ethel)
    provision_select_group
    [[ "$group" == rg-fixture && "$group_missing" == false ]]
    export GROUP_MISSING=true
    env_values[AZETHEL_PENDING_RESOURCE_GROUP]=rg-fixture
    provision_select_group
    [[ "$group" == rg-fixture && "$group_missing" == true ]]
    unset "env_values[AZETHEL_PENDING_RESOURCE_GROUP]"
    provision_select_group
    [[ "$group" =~ ^rg-ethel-[a-f0-9]{8}$ && "$group_missing" == true ]]
    export GROUP_EXISTS_RESPONSE="true false"
    provision_select_group
  '
  [ "$status" -eq 1 ]
  [[ "$output" == *'Azure did not confirm whether'* ]]
  ! grep -Eq '^az group create|^azd (env set|provision)' "$TOOL_LOG"
}

@test "opt-in group creation requires consent and persists the new lifetime before Azure creation" {
  export GROUP_MISSING=true FAIL_USAGE=true
  jq 'del(.AZURE_RESOURCE_GROUP)' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  run "$CLI" provision --create-resource-group --location swedencentral --skip-postgres
  [ "$status" -eq 2 ]
  [[ "$output" == *'Create the resource group and billable infrastructure in rg-ethel-'* ]]
  ! grep -Eq '^az group create|^azd (env set|provision)' "$TOOL_LOG"

  export FAIL_VALIDATE=true
  run "$CLI" provision --create-resource-group --location swedencentral --skip-postgres --yes
  [ "$status" -eq 1 ]
  local created_group
  created_group=$(jq -r .AZURE_RESOURCE_GROUP "$AZD_STATE")
  [[ "$created_group" =~ ^rg-ethel-[a-f0-9]{8}$ ]]
  [[ "$output" == *"Resource group $created_group created. It is not rolled back"* ]]
  ! grep -q '^azd provision' "$TOOL_LOG"
  unset FAIL_VALIDATE

  run "$CLI" provision --create-resource-group --location swedencentral --skip-postgres --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *'Azure will enforce quota during provisioning'* ]]
  [ "$(grep -c '^az group create ' "$TOOL_LOG")" -eq 1 ]
  awk '/^az group create/ {create=NR}
       /^az deployment group validate / {validate=NR}
      /^azd env set AZURE_RESOURCE_GROUP=/ {save=NR}
       /^azd provision/ {provision=NR}
       END {exit !(save && save<create && create<validate && validate<provision)}' "$TOOL_LOG"
  jq -e --arg group "$created_group" '.AZURE_RESOURCE_GROUP == $group and .AZETHEL_PENDING_RESOURCE_GROUP == ""' "$AZD_STATE"
}

@test "resource group opt-in preserves explicit targets regardless of a new prefix" {
  run "$CLI" provision --create-resource-group --project-prefix 'Invalid!' --yes
  [ "$status" -eq 2 ]
  ! grep -q '^az group ' "$TOOL_LOG"
  jq '.KEY_VAULT_NAME="kv-fixture"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  run "$CLI" provision --create-resource-group --project-prefix retry --yes --skip-postgres
  [ "$status" -eq 0 ]
  ! grep -q '^az group create' "$TOOL_LOG"
  jq -e '.AZURE_RESOURCE_GROUP == "rg-fixture" and .KEY_VAULT_NAME == "kv-fixture"' "$AZD_STATE"
}

@test "reported vCPU shortfall blocks provisioning before resource group creation" {
  export GROUP_MISSING=true
  export USAGE_RESPONSE='[{"name":{"value":"cores"},"limit":"10","currentValue":"9"}]'
  run "$CLI" provision --create-resource-group --yes --skip-postgres
  [ "$status" -eq 2 ]
  [[ "$output" == *'regional vCPU quota: 1 vCPUs available'* ]]
  ! grep -Eq '^az group create|^azd (env set|provision)' "$TOOL_LOG"
}

@test "restricted node error identifies the effective region and a location override changes the check" {
  export RESTRICT_REGION=switzerlandnorth GROUP_MISSING=true
  jq '.AZURE_LOCATION="switzerlandnorth"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  run "$CLI" provision --create-resource-group --skip-postgres --yes
  [ "$status" -eq 2 ]
  [[ "$output" == *'Node prerequisites blocked provisioning in switzerlandnorth.'* ]]
  [[ "$output" == *'diagnose --location switzerlandnorth'* ]]
  ! grep -Eq '^az group create|^azd (env set|provision)' "$TOOL_LOG"

  run "$CLI" provision --create-resource-group --skip-postgres --location swedencentral
  [ "$status" -eq 2 ]
  [[ "$output" == *'billable infrastructure in rg-ethel-'* ]]
  ! grep -Eq '^az group create|^azd (env set|provision)' "$TOOL_LOG"
}

@test "compiled vault settings omit purge protection by default and enable it only when requested" {
  command -v bicep >/dev/null || skip "Standalone Bicep CLI is required for template regression checks."
  [ "$(jq -r '.data.KEY_VAULT_ENABLE_PURGE_PROTECTION' "$TEST_ROOT/config/settings.json")" = false ]
  local enabled
  for enabled in false true; do
    jq --arg enabled "$enabled" '.data.KEY_VAULT_ENABLE_PURGE_PROTECTION=$enabled' \
      "$TEST_ROOT/config/settings.json" >"$TEST_ROOT/config/settings.next"
    mv "$TEST_ROOT/config/settings.next" "$TEST_ROOT/config/settings.json"
    run bicep build "$TEST_ROOT/infra/modules/shared.bicep" --stdout
    [ "$status" -eq 0 ]
    printf '%s\n' "$output" | jq -e --arg enabled "$enabled" '
      any(.variables[] | objects; .data.KEY_VAULT_ENABLE_PURGE_PROTECTION == $enabled) and
      ([.resources[] | select(.type == "Microsoft.KeyVault/vaults")] |
        length == 1 and
        (.[0].properties | contains("if(equals(variables('\''platformSettings'\'').KEY_VAULT_ENABLE_PURGE_PROTECTION, '\''true'\''), createObject('\''enablePurgeProtection'\'', true()), createObject())")) and
        (.[0].properties | contains("'\''enableSoftDelete'\'', true(), '\''softDeleteRetentionInDays'\'', 7")))
    '
  done
}

@test "compiled infrastructure preserves the required AKS API subnet delegation on redeployment" {
  command -v bicep >/dev/null || skip "Standalone Bicep CLI is required for template regression checks."
  run bicep build "$TEST_ROOT/infra/main.bicep" --stdout
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | jq -e '
    [.. | objects | select(.type? == "Microsoft.Network/virtualNetworks") |
      .properties.subnets[]] as $subnets |
    [$subnets[] | select(.name == "aks-api")] |
    length == 1 and
    any(.[0].properties.delegations[]; .properties.serviceName == "Microsoft.ContainerService/managedClusters")
  '
}

@test "compiled AKS template assigns cluster admin to the deployment identity at cluster scope" {
  command -v bicep >/dev/null || skip "Standalone Bicep CLI is required for template regression checks."
  run bicep build "$TEST_ROOT/infra/main.bicep" --stdout
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | jq -e '
    .resources[] | select(.name == "aks") | .properties |
    (.parameters.clusterAdminPrincipalId.value | contains("if(empty(parameters('\''clusterAdminPrincipalIdOverride'\'')), parameters('\''clusterAdminPrincipalId'\''), parameters('\''clusterAdminPrincipalIdOverride'\''))")) and
    (.template | .variables.clusterAdminRole == "b1ff04bb-8a4e-4dc4-8eb5-8693973ce19b" and
      ([.resources[] | select(.type == "Microsoft.Authorization/roleAssignments")] |
        length == 1 and
        (.[0].scope | contains("Microsoft.ContainerService/managedClusters")) and
        (.[0].name | contains("clusterAdminPrincipalId")) and
        .[0].properties.principalId == "[parameters('\''clusterAdminPrincipalId'\'')]" and
        (.[0].dependsOn | any(contains("Microsoft.ContainerService/managedClusters")))))
  '
  jq -e '.parameters.clusterAdminPrincipalId.value == "${AZURE_PRINCIPAL_ID}" and
    .parameters.clusterAdminPrincipalIdOverride.value == "${AKS_CLUSTER_ADMIN_PRINCIPAL_ID}" and
    .parameters.aiLocation.value == "${AZURE_AI_LOCATION}" and
    .parameters.embeddingCapacity.value == "${AZURE_AI_EMBEDDING_CAPACITY}" and
    .parameters.inferenceCapacity.value == "${AZURE_AI_INFERENCE_CAPACITY}"' "$TEST_ROOT/infra/main.parameters.json"
}

@test "compiled Foundry account is private and orders models before private endpoint and project" {
  command -v bicep >/dev/null || skip "Standalone Bicep CLI is required for template regression checks."
  run bicep build "$TEST_ROOT/infra/main.bicep" --stdout
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | jq -e '
    . as $root |
    $root.resources[] | select(.name == "foundry") as $foundryModule |
    $foundryModule.properties.template.resources as $resources |
    ($resources[] | select(.type == "Microsoft.CognitiveServices/accounts")) as $account |
    ($resources[] | select(.type == "Microsoft.CognitiveServices/accounts/projects")) as $project |
    ($resources[] | select(.type == "Microsoft.Network/privateEndpoints")) as $endpoint |
    ($resources[] | select(.type == "Microsoft.CognitiveServices/accounts/deployments" and
      (.name | contains("inferenceDeploymentName")))) as $inference |
    ($foundryModule.properties.template.variables |
      to_entries | map(select(.value == [
        "privatelink.openai.azure.com"
      ])) | length == 1) and
    $account.properties.publicNetworkAccess == "Disabled" and
    $account.properties.networkAcls.defaultAction == "Deny" and
    $account.properties.allowProjectManagement == true and
    ($foundryModule.properties.parameters.privateEndpointSubnetId.value |
      endswith(".outputs.userSubnetId.value]")) and
    $endpoint.properties.privateLinkServiceConnections[0].properties.groupIds == ["account"] and
    any($inference.dependsOn[]; contains("accounts/deployments") and contains("embeddingDeploymentName")) and
    any($endpoint.dependsOn[]; contains("accounts/deployments") and contains("inferenceDeploymentName")) and
    any($project.dependsOn[]; contains("Microsoft.Network/privateEndpoints")) and
    ($root.outputs | has("AI_ACCOUNT_KEY") | not)
  '
}

@test "compiled infrastructure creates PostgreSQL DNS only when PostgreSQL is enabled" {
  command -v bicep >/dev/null || skip "Standalone Bicep CLI is required for template regression checks."
  run bicep build "$TEST_ROOT/infra/main.bicep" --stdout
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | jq -e '
    .resources[] | select(.name == "network") as $network |
    ($network.properties.template.resources |
      map(select(.type == "Microsoft.Network/privateDnsZones" or
        .type == "Microsoft.Network/privateDnsZones/virtualNetworkLinks")) |
      length == 2 and all(.[]; .condition == "[parameters('\''provisionPostgres'\'')]")) and
    $network.properties.parameters.provisionPostgres.value ==
      "[equals(parameters('\''provisionPostgres'\''), '\''true'\'')]"
  '
}

@test "compiled Foundry template isolates optional project role assignment in a conditional child deployment" {
  command -v bicep >/dev/null || skip "Standalone Bicep CLI is required for template regression checks."
  run bicep build "$TEST_ROOT/infra/main.bicep" --stdout
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | jq -e '
    .resources[] | select(.name == "foundry") | .properties |
    .parameters.adminPrincipalId.value == "[toLower(parameters('\''clusterAdminPrincipalId'\''))]" and
    .parameters.grantFoundryUserRole.value == "[parameters('\''grantFoundryUserRole'\'')]" and
    (.template) as $foundry |
    ([ $foundry.resources[] | select(.type == "Microsoft.Authorization/roleAssignments")]) as $accountRoles |
    ([ $foundry.resources[] | select(.type == "Microsoft.Resources/deployments" and
      .name == "foundry-user-role")]) as $roleModules |
    ($accountRoles | length) == 1 and
    any($accountRoles[]; (.scope | contains("Microsoft.CognitiveServices/accounts")) and
      (.name | contains("adminPrincipalId")) and
      .properties.principalId == "[parameters('\''adminPrincipalId'\'')]" and
      (.properties.roleDefinitionId | contains("openAIUserRole"))) and
    ($roleModules | length) == 1 and
    $roleModules[0].condition == "[parameters('\''grantFoundryUserRole'\'')]" and
    any($roleModules[0].properties.template.resources[]; .type == "Microsoft.Authorization/roleAssignments" and
      (.scope | contains("Microsoft.CognitiveServices/accounts/projects")) and
      (.properties.roleDefinitionId | contains("foundryUserRole")))
  '
}

@test "managed identity region is an explicit stable input shared by all four identities" {
  command -v bicep >/dev/null || skip "Standalone Bicep CLI is required for template regression checks."
  run bicep build "$TEST_ROOT/infra/main.bicep" --stdout
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | jq -e '
    .parameters.identityLocation.defaultValue == "[resourceGroup().location]" and
    ([.resources[] | select(.name == "identities")][0].properties.parameters.identityLocation.value ==
      "[parameters('\''identityLocation'\'')]") and
    ([.resources[] | select(.name == "identities")][0].properties.template.resources |
      [.[] | select(.type == "Microsoft.ManagedIdentity/userAssignedIdentities")] |
      length == 4 and all(.[]; .location == "[parameters('\''identityLocation'\'')]"))
  '
}

@test "provision passes the verified deployment identity for users and service principals" {
  local type
  for type in user servicePrincipal; do
    : >"$TOOL_LOG"
    export ACCOUNT_TYPE=$type AZURE_PRINCIPAL_ID=aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa
    run "$CLI" provision --yes --skip-postgres
    [ "$status" -eq 0 ]
    jq -e '.parameters.clusterAdminPrincipalId.value == "33333333-3333-3333-3333-333333333333"' "$TEST_ROOT/validated-parameters.json"
    grep -q '^cluster admin principal=33333333-3333-3333-3333-333333333333$' "$TOOL_LOG"
    [[ "$output" == *'Assigned AKS RBAC Cluster Admin to 33333333-3333-3333-3333-333333333333 (deployment identity).'* ]]
  done
}

@test "provision preserves independent AI region and deployment overrides as typed parameters" {
  jq '.AZURE_AI_LOCATION="northeurope" |
    .AZURE_AI_EMBEDDING_CAPACITY="20" |
    .AZURE_AI_INFERENCE_CAPACITY="25" |
    .AZURE_AI_ACTIVE_KEY="key2"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  run "$CLI" provision --yes --skip-postgres
  [ "$status" -eq 0 ]
  jq -e '.AZURE_LOCATION == "swedencentral" and .AZURE_AI_LOCATION == "northeurope" and
    .AZURE_AI_EMBEDDING_CAPACITY == "20" and .AZURE_AI_INFERENCE_CAPACITY == "25" and
    .AZURE_AI_ACTIVE_KEY == "key2"' "$AZD_STATE"
  jq -e '.parameters.aiLocation.value == "northeurope" and
    .parameters.embeddingCapacity.value == 20 and
    .parameters.inferenceCapacity.value == 25' "$TEST_ROOT/validated-parameters.json"
  [ "$(cat "$AI_VAULT_SECRET")" = unused-model-api-key ]
}

@test "provision rejects invalid active Foundry key selector before mutations" {
  export AZURE_AI_ACTIVE_KEY=key3
  run "$CLI" provision --yes --skip-postgres
  [ "$status" -eq 2 ]
  [[ "$output" == *'AZURE_AI_ACTIVE_KEY must be key1 or key2'* ]]
  ! grep -Eq '^azd (env set|provision)|^az (provider register|group create|deployment group validate)' "$TOOL_LOG"
}

@test "CI can set an AKS admin distinct from the authenticated deployer unless the environment has a saved recipient" {
  export ACCOUNT_TYPE=servicePrincipal AKS_CLUSTER_ADMIN_PRINCIPAL_ID=AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA
  run "$CLI" provision --yes --skip-postgres
  [ "$status" -eq 0 ]
  jq -e '.parameters | .clusterAdminPrincipalId.value == "33333333-3333-3333-3333-333333333333" and
    .clusterAdminPrincipalIdOverride.value == "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"' "$TEST_ROOT/validated-parameters.json"
  grep -q '^cluster admin override=AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA$' "$TOOL_LOG"
  [[ "$output" == *'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa (override); deployer: 33333333-3333-3333-3333-333333333333.'* ]]
  [[ "$output" == *'Assigned AKS RBAC Cluster Admin to aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa (override).'* ]]
  jq -e 'has("AKS_CLUSTER_ADMIN_PRINCIPAL_ID") | not' "$AZD_STATE"

  jq '.AKS_CLUSTER_ADMIN_PRINCIPAL_ID="44444444-4444-4444-4444-444444444444"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  run "$CLI" validate --skip-postgres
  [ "$status" -eq 0 ]
  jq -e '.parameters.clusterAdminPrincipalIdOverride.value == "44444444-4444-4444-4444-444444444444"' "$TEST_ROOT/validated-parameters.json"
}

@test "provision does not report assignment success when Azure returns a different AKS admin" {
  export DEPLOYED_ADMIN_PRINCIPAL_ID=44444444-4444-4444-4444-444444444444
  run "$CLI" provision --yes --skip-postgres
  [ "$status" -eq 1 ]
  [[ "$output" == *'AKS deployment did not confirm the expected RBAC Cluster Admin recipient'* ]]
  [[ "$output" != *'Assigned AKS RBAC Cluster Admin'* ]]
}

@test "invalid AKS admin override stops provisioning before any mutations" {
  export AKS_CLUSTER_ADMIN_PRINCIPAL_ID=not-an-object-id
  run "$CLI" provision --yes --skip-postgres
  [ "$status" -eq 2 ]
  [[ "$output" == *'AKS_CLUSTER_ADMIN_PRINCIPAL_ID must be an Entra object ID'* ]]
  ! grep -Eq '^azd (env set|provision)|^az (provider register|group create|deployment group validate)' "$TOOL_LOG"
}

@test "compiled infrastructure carries custom shared SKUs and uses the bootstrap principal as PostgreSQL administrator" {
  command -v bicep >/dev/null || skip "Standalone Bicep CLI is required for template regression checks."
  local config="$TEST_ROOT/config/settings.json"
  jq '.data.ACR_SKU_NAME = "Premium" | .data.KEY_VAULT_SKU_NAME = "premium" |
    .data.STORAGE_SKU_NAME = "Standard_ZRS" | .data.STORAGE_ACCESS_TIER = "Cool"' "$config" >"$config.next"
  mv "$config.next" "$config"
  run bicep build "$TEST_ROOT/infra/main.bicep" --stdout
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | jq -e '
    def deployment($name): .resources[] | select(.name == $name);
    def configured($key; $expected; $actual):
      any(.variables[] | objects; .data[$key] == $expected) and
      ($actual | endswith("." + $key + "]"));
    (deployment("shared") | .properties.template |
      (.resources | INDEX(.type)) as $resources |
      configured("ACR_SKU_NAME"; "Premium"; $resources["Microsoft.ContainerRegistry/registries"].sku.name) and
      any(.variables[] | objects; .data.KEY_VAULT_SKU_NAME == "premium") and
      ($resources["Microsoft.KeyVault/vaults"].properties |
        contains("'\''name'\'', variables('\''platformSettings'\'').KEY_VAULT_SKU_NAME")) and
      configured("STORAGE_SKU_NAME"; "Standard_ZRS"; $resources["Microsoft.Storage/storageAccounts"].sku.name) and
      configured("STORAGE_ACCESS_TIER"; "Cool"; $resources["Microsoft.Storage/storageAccounts"].properties.accessTier)) and
    (deployment("postgres") | .properties |
      (.parameters.bootstrapIdentityPrincipalId.value | endswith(".outputs.bootstrapIdentityPrincipalId.value]")) and
      any(.template.resources[] | select(.type == "Microsoft.DBforPostgreSQL/flexibleServers/administrators");
        .name | contains("bootstrapIdentityPrincipalId")))
  '
}

@test "provision applies defaults and orders dependencies vault access secret storage and PostgreSQL internally" {
  export AZURE_RESOURCE_GROUP=rg-stale AZURE_SUBSCRIPTION_ID=stale AZURE_TENANT_ID=stale
  export FAIL_METADATA=true
  run "$CLI" provision --yes --no-progress --verbose
  [ "$status" -eq 0 ]
  [[ "$output" == *'Applications were not deployed.'*'./azethel deploy --check'* ]]
  [[ "$output" == *'Validating infrastructure parameters'*'Deploying shared services (Key Vault) before PostgreSQL'*'Provisioning infrastructure including PostgreSQL'*'Checking the completed postgres deployment'* ]]
  [[ "$output" != *'|  + '* && "$output" != *'|  > '* ]]
  [[ "$output" == *'Azure portal: https://portal.azure.com/#browse/resourcegroups'* ]]
  [[ "$output" == *'Deploying shared services (Key Vault) before PostgreSQL'* ]]
  jq -e '.AZURE_LOCATION == "swedencentral" and .AKS_KUBERNETES_VERSION == "1.36" and
    .AZURE_AI_LOCATION == "swedencentral" and
    .AZURE_AI_ACTIVE_KEY == "key1" and
    .AZURE_AI_EMBEDDING_MODEL_NAME == "text-embedding-3-large" and
    .AZURE_AI_INFERENCE_MODEL_NAME == "gpt-5.4-mini" and
    .PROVISION_BOOTSTRAP_ONLY == "false" and
    .PROVISION_POSTGRES == "true" and
    .POSTGRES_ADMIN_PASSWORD == "akvs://11111111-1111-1111-1111-111111111111/kv-fixture/postgres-admin-password"' "$AZD_STATE"
  jq -e '.parameters.aiLocation.value == "swedencentral" and
    .parameters.embeddingModelName.value == "text-embedding-3-large" and
    .parameters.embeddingCapacity.value == 10 and
    .parameters.inferenceModelName.value == "gpt-5.4-mini" and
    .parameters.inferenceCapacity.value == 10' "$TEST_ROOT/validated-parameters.json"
  [ "$(grep '^provision bootstrap=' "$TOOL_LOG")" = "$(printf 'provision bootstrap=true phase=false\nprovision bootstrap=false phase=true')" ]
  [ "$(grep '^provision phase=' "$TOOL_LOG")" = "$(printf 'provision phase=false\nprovision phase=true')" ]
  awk '/az deployment group validate/ { validate=NR } /azd env set AZURE_LOCATION/ { save=NR }
    /phase=false/ { core=NR } /az role assignment create/ { grant=NR }
    /az keyvault secret set .*--name postgres-admin-password/ { secret=NR } /phase=true/ { pg=NR }
    END { exit !(validate && validate < save && save < core && core < grant && grant < secret && secret < pg) }' "$TOOL_LOG"
  [ -s "$VAULT_SECRET" ]
  [[ "$(cat "$VAULT_SECRET")" == Az9!* ]]
  [ "$(cat "$AI_VAULT_SECRET")" = fixture-model-api-key ]
  ! grep -Fq "$(cat "$VAULT_SECRET")" "$TOOL_LOG" "$AZD_STATE"
  ! grep -Fq "$(cat "$AI_VAULT_SECRET")" "$TOOL_LOG" "$AZD_STATE"
  [[ "$output" != *"$(cat "$AI_VAULT_SECRET")"* ]]
  [[ "$output" != *"$(cat "$VAULT_SECRET")"* ]]
  secret_file=$(sed -n 's/.*--file \([^ ]*\).*/\1/p' "$TOOL_LOG")
  [ ! -e "$secret_file" ]

  cp "$VAULT_SECRET" "$TEST_ROOT/original-secret"
  : >"$TOOL_LOG"
  run "$CLI" provision --yes --no-progress --verbose --postgres-sku-name Standard_D4s_v3 --postgres-sku-tier GeneralPurpose
  [ "$status" -eq 0 ]
  [[ "$output" == *'Provisioning infrastructure including PostgreSQL'* && "$output" != *'|  - '* ]]
  cmp "$VAULT_SECRET" "$TEST_ROOT/original-secret"
  ! grep -Eq 'role assignment create|keyvault secret set|phase=false' "$TOOL_LOG"
  [ "$(grep -c '^provision phase=true$' "$TOOL_LOG")" -eq 1 ]
  jq -e '.POSTGRES_SKU_NAME == "Standard_D4s_v3" and .POSTGRES_SKU_TIER == "GeneralPurpose"' "$AZD_STATE"
}

@test "validate uses effective settings and does not mutate Azure or the selected environment" {
  cp "$AZD_STATE" "$TEST_ROOT/before.json"
  run "$CLI" validate --location northeurope --postgres-sku-name Standard_D4s_v3 --postgres-sku-tier GeneralPurpose
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = 'Infrastructure validation passed.' ]
  [[ "${lines[1]}" =~ ^Total\ time:\ [0-9]+:[0-5][0-9]$ ]]
  cmp "$AZD_STATE" "$TEST_ROOT/before.json"
  jq -e '.parameters | .location.value == "northeurope" and
    .postgresSkuName.value == "Standard_D4s_v3" and .postgresSkuTier.value == "GeneralPurpose" and
    .provisionPostgres.value == "true" and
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
  [[ "$output" == *'|  ! Deploy shared services (Key Vault) (interrupted or failed)'* ]]
  [[ "$output" != *'|  + Deploy shared services (Key Vault)'* && "$output" != *'|  + Verify deployed resources'* ]]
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

@test "provision retries transient Azure conflicts without repeating secret preparation" {
  cat >"$TOOLS/sleep" <<'STUB'
#!/usr/bin/env bash
printf 'retry wait %s\n' "$1" >>"$TOOL_LOG"
STUB
  chmod +x "$TOOLS/sleep"
  export TRANSIENT_PROVISION_FAILURES=1
  export PROVISION_STDOUT="Foundry account provisioning state is Accepted"
  run "$CLI" provision --yes --no-progress
  [ "$status" -eq 0 ]
  [[ "$output" == *'retrying provisioning in 30s (attempt 2/4)'* ]]
  [[ "$output" == *'Infrastructure provisioning completed.'* ]]
  [ "$(grep -c '^provision phase=false$' "$TOOL_LOG")" -eq 2 ]
  [ "$(grep -c '^provision phase=true$' "$TOOL_LOG")" -eq 1 ]
  [ "$(grep -c '^az keyvault secret set .*--name postgres-admin-password ' "$TOOL_LOG")" -eq 1 ]

  cp "$VAULT_SECRET" "$TEST_ROOT/original-secret"
  rm "$TEST_ROOT/provision-attempts"
  : >"$TOOL_LOG"
  export PROVISION_STDERR="AccountProvisioningStateNotSucceeded: provisioning state is Updating"
  run "$CLI" provision --yes --no-progress
  [ "$status" -eq 0 ]
  [ "$(grep -c '^provision phase=true$' "$TOOL_LOG")" -eq 2 ]
  ! grep -q '^provision phase=false$\|keyvault secret set .*--name postgres-admin-password ' "$TOOL_LOG"
  cmp "$VAULT_SECRET" "$TEST_ROOT/original-secret"
}

@test "provision bounds conflict retries and preserves final diagnostics" {
  cat >"$TOOLS/sleep" <<'STUB'
#!/usr/bin/env bash
printf 'retry wait %s\n' "$1" >>"$TOOL_LOG"
STUB
  chmod +x "$TOOLS/sleep"
  export TRANSIENT_PROVISION_FAILURES=10
  run "$CLI" provision --yes --no-progress --skip-postgres
  [ "$status" -eq 1 ]
  [ "$(grep -c '^azd provision ' "$TOOL_LOG")" -eq 4 ]
  [ "$(grep '^retry wait ' "$TOOL_LOG")" = $'retry wait 30\nretry wait 60\nretry wait 120' ]
  [[ "$output" == *'RequestConflict: another operation is in progress'* ]]
  [[ "$output" == *'No further lifecycle steps were attempted'* ]]
  ! grep -q 'deployment group show\|keyvault secret' "$TOOL_LOG"
}

@test "provision retry budget includes command and backoff time" {
  run bash -s <<'SCRIPT'
set -euo pipefail
source "$TEST_ROOT/scripts/runtime.sh"
source "$TEST_ROOT/scripts/commands/provision.sh"
work="$TEST_ROOT/retry"
mkdir "$work"
command_name=provision verbose=false rich=false
calls=0
run_capture() {
  printf 'capture %s %s\n' "$2" "$3"
  : >"$work/command.err"
  if [[ "$3" == sleep ]]; then
    SECONDS=$((SECONDS + $4))
    return 0
  fi
  calls=$((calls + 1))
  (( calls < 2 )) || return 0
  SECONDS=$((SECONDS + 20))
  printf 'RequestConflict\n' >"$1"
  RUN_ERROR='azd failed'
  return 7
}
provision_run 100 testing azd provision --no-prompt
SCRIPT
  [ "$status" -eq 0 ]
  [[ "$output" == *'capture 100 azd'*'capture 35 sleep'*'capture 50 azd'* ]]
}

@test "provision does not retry permanent errors timeouts or insufficient remaining budget" {
  for failure in AuthorizationFailed Forbidden BadRequest InvalidTemplate InvalidParameter MissingRequiredParameter QuotaExceeded InsufficientQuota RequestDisallowedByPolicy timeout killed missing budget; do
    run env FAILURE="$failure" bash -s <<'SCRIPT'
set -euo pipefail
source "$TEST_ROOT/scripts/runtime.sh"
source "$TEST_ROOT/scripts/commands/provision.sh"
work="$TEST_ROOT/retry-$FAILURE"
mkdir "$work"
command_name=provision verbose=false rich=false
run_capture() {
  printf 'capture %s\n' "$3"
  [[ "$3" != sleep ]] || exit 99
  printf 'RequestConflict\n' >"$1"
  printf '%s\n' "$FAILURE" >"$work/command.err"
  RUN_ERROR='azd failed'
  case "$FAILURE" in
    timeout) return 124 ;;
    killed) return 137 ;;
    missing) return 127 ;;
    budget) SECONDS=$((SECONDS + 80)) ;;
  esac
  return 7
}
provision_run 100 testing azd provision --no-prompt
SCRIPT
    [ "$status" -eq 1 ]
    [[ "$output" != *'retrying provisioning'* ]]
    [ "$(printf '%s\n' "$output" | grep -c '^capture azd$')" -eq 1 ]
  done
}

@test "provision omits PostgreSQL without a CLI progress list" {
  run "$CLI" provision --yes --no-progress --skip-postgres --verbose
  [ "$status" -eq 0 ]
  [[ "$output" == *'Provisioning infrastructure without PostgreSQL'* && "$output" != *'|  - '* && "$output" != *'|  + '* ]]
  [ "$(cat "$AI_VAULT_SECRET")" = fixture-model-api-key ]
  ! grep -q 'postgres-admin-password\|phase=true' "$TOOL_LOG"
}

@test "interactive provisioning uses validate-style task output and keeps no-color support" {
  run env -u NO_COLOR TERM=xterm-256color script -qec \
    'stty cols 100 rows 30; "$CLI" provision --yes --skip-postgres --no-progress --verbose' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Provisioning infrastructure without PostgreSQL'* && "$output" != *'INFRASTRUCTURE  /  PROVISION'* && "$output" != *'✓  Provision infrastructure'* ]]
  [[ "$output" == *$'\033]8;;https://portal.azure.com/#dashboard\033\\Azure Dashboard\033]8;;\033\\'* && "$output" != *'Azure portal'* ]]
  [[ "$output" == *'azEthel'* && "$output" != *'+-------------------------------------+'* ]]
  [[ "$output" != *'Progress follows the actual deployment phases'* ]]
  [[ "$output" == *$'\033['* ]]
  run env TERM=xterm-256color script -qec \
    'stty cols 100 rows 30; "$CLI" provision --yes --skip-postgres --no-progress --no-color' /dev/null
  [ "$status" -eq 0 ]
    [[ "$output" == *'Infrastructure provisioning completed.'* &&
      "$output" != *'|  > Provision infrastructure'* && "$output" != *'Azure portal'* ]]
  ! printf '%s' "$output" | grep -qE $'\033\\[[0-9;]*(38|48|91|92|93)[;m:]'
}

@test "[heavy] interactive provisioning animates only when progress is enabled" {
  export PROVISION_DELAY=1
  run env -u NO_COLOR TERM=xterm-256color script -qec \
    'stty cols 100 rows 30; "$CLI" provision --yes --skip-postgres' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Provisioning infrastructure without PostgreSQL'* ]]
  printf '%s' "$output" | grep -qE '[⣽⣻⢿⡿⣟⣯⣷⣾]'
  run env -u NO_COLOR TERM=xterm-256color script -qec \
    'stty cols 100 rows 30; "$CLI" provision --yes --skip-postgres --no-progress --verbose' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Provisioning infrastructure without PostgreSQL'* && "$output" != *'│  ◉'* ]]
  ! printf '%s' "$output" | grep -qE '[⣽⣻⢿⡿⣟⣯⣷⣾]'
}

@test "provision emits ordered timeline events to the UI without duplicate progress logs" {
  export AZETHEL_TUI_SOCKET=fixture
  run "$CLI" provision --yes --no-progress --skip-postgres
  [ "$status" -eq 0 ]
  [[ "$output" == *$'AZETHEL_TIMELINE\tplan\ttarget\tCheck Azure target and settings'* ]]
  [[ "$output" == *$'AZETHEL_TIMELINE\tskip\tsecret\tPrepare PostgreSQL secret'* ]]
  [[ "$output" == *$'AZETHEL_TIMELINE\tstart\tdeploy\tProvision infrastructure'*$'AZETHEL_TIMELINE\tdone\tdeploy\tProvision infrastructure'*$'AZETHEL_TIMELINE\tstart\tverify\tVerify deployed resources'* ]]
  [[ "$output" != *$'AZETHEL_PROGRESS\t'* ]]

  export FAIL_PROVISION=true
  run "$CLI" provision --yes --no-progress --skip-postgres
  [ "$status" -eq 1 ]
  [[ "$output" == *$'AZETHEL_TIMELINE\tfail\tdeploy\tProvision infrastructure'* ]]
  [[ "$output" != *$'AZETHEL_TIMELINE\tdone\tdeploy\tProvision infrastructure'* ]]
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

@test "provision registers missing required providers after confirmation and before environment changes" {
  export PROVIDERS_RESPONSE
  PROVIDERS_RESPONSE=$(jq -nc '["Microsoft.Authorization","Microsoft.Compute","Microsoft.ContainerRegistry",
    "Microsoft.ContainerService","Microsoft.CognitiveServices","Microsoft.DBforPostgreSQL",
    "Microsoft.Insights","Microsoft.KeyVault","Microsoft.ManagedIdentity","Microsoft.Network",
    "Microsoft.OperationalInsights","Microsoft.PolicyInsights","Microsoft.Storage"] |
    map({namespace:.,registrationState:(if . == "Microsoft.PolicyInsights" or
      . == "Microsoft.DBforPostgreSQL" then "NotRegistered"
      elif . == "Microsoft.CognitiveServices" then "Registering"
      else "Registered" end)})')
  cp "$AZD_STATE" "$TEST_ROOT/before.json"
  run "$CLI" provision --yes --skip-postgres --verbose
  [ "$status" -eq 0 ]
  [ "$(grep '^az provider register ' "$TOOL_LOG")" = "$(printf '%s\n' \
    'az provider register --namespace Microsoft.CognitiveServices --subscription 11111111-1111-1111-1111-111111111111 --wait' \
    'az provider register --namespace Microsoft.DBforPostgreSQL --subscription 11111111-1111-1111-1111-111111111111 --wait' \
    'az provider register --namespace Microsoft.PolicyInsights --subscription 11111111-1111-1111-1111-111111111111 --wait')" ]
  [ "$(grep -c '^az provider show ' "$TOOL_LOG")" -eq 3 ]
  awk '/az provider register/ { register=NR } /az deployment group validate/ { validate=NR }
    /azd env set AZURE_LOCATION/ { save=NR }
    /azd provision/ { deploy=NR } END { exit !(register && register < validate && validate < save && save < deploy) }' "$TOOL_LOG"
  [[ "$output" == *'Registering Azure resource provider Microsoft.PolicyInsights'* && "$output" != *'|  + '* ]]

  : >"$TOOL_LOG"
  run "$CLI" validate --skip-postgres
  [ "$status" -eq 2 ]
  [[ "$output" == *'One or more required Azure resource providers are not registered'* ]]
  ! grep -Eq '^azd env set|^azd provision|^az deployment|^az provider register' "$TOOL_LOG"

  setup_target_prompts
  export CONFIRM_TARGETS=true
  : >"$PROMPT_LOG"
  : >"$TOOL_LOG"
  run env TERM=xterm-256color script -qec '"$CLI" provision --skip-postgres --no-progress' /dev/null
  [ "$status" -eq 0 ]
  [ "$(grep -c '^confirm ' "$TOOL_LOG")" -eq 1 ]
  [ "$(wc -l <"$PROMPT_LOG")" -eq 1 ]
  grep -q '^Create billable infrastructure ' "$PROMPT_LOG"
}

@test "unverifiable PolicyInsights metadata and query failures never start deployment" {
  local response
  for response in null '[]' 'malformed PRIVATE-PROVIDER-ERROR'; do
    export PROVIDERS_RESPONSE="$response"
    run "$CLI" provision --yes --skip-postgres
    [ "$status" -eq 2 ]
    [[ "$output" == *'Cannot safely verify the required Azure resource providers'* && "$output" != *PRIVATE-PROVIDER-ERROR* ]]
  done
  for response in Unregistering Unknown; do
    export PROVIDERS_RESPONSE
    PROVIDERS_RESPONSE=$(jq -c --arg state "$response" \
      'map(if .namespace == "Microsoft.PolicyInsights" then .registrationState=$state else . end)' \
      <<<"$REGISTERED_PROVIDERS")
    run "$CLI" provision --yes --skip-postgres
    [ "$status" -eq 2 ]
    [[ "$output" == *'Cannot safely verify the required Azure resource providers'* ]]
  done
  export FAIL_PROVIDERS=true
  run "$CLI" provision --yes --skip-postgres
  [ "$status" -eq 1 ]
  [[ "$output" == *'Checking required Azure resource provider registrations failed'* && "$output" != *PRIVATE-PROVIDER-ERROR* ]]
  ! grep -Eq '^azd env set|^azd provision --no-prompt|^az deployment group (create|start)|^az keyvault|^az provider register' "$TOOL_LOG"

  unset FAIL_PROVIDERS
  PROVIDERS_RESPONSE=$(jq -c 'map(if .namespace == "Microsoft.PolicyInsights" then
    .registrationState="NotRegistered" else . end)' <<<"$REGISTERED_PROVIDERS")
  export PROVIDERS_RESPONSE
  export FAIL_PROVIDER_REGISTER=Microsoft.PolicyInsights
  : >"$TOOL_LOG"
  run "$CLI" provision --yes --skip-postgres
  [ "$status" -eq 1 ]
  [[ "$output" == *'Registering Azure resource provider Microsoft.PolicyInsights (waiting for completion) failed'* ]]
  ! grep -Eq '^azd env set|^azd provision --no-prompt|^az deployment group (create|start)' "$TOOL_LOG"

  unset FAIL_PROVIDER_REGISTER
  export PROVIDERS_RESPONSE='[{"namespace":"Microsoft.Authorization","registrationState":"NotRegistered"},{"namespace":"Microsoft.Compute","registrationState":"Registered"},{"namespace":"Microsoft.ContainerRegistry","registrationState":"Registered"},{"namespace":"Microsoft.ContainerService","registrationState":"Registered"},{"namespace":"Microsoft.CognitiveServices","registrationState":"Registered"},{"namespace":"Microsoft.DBforPostgreSQL","registrationState":"Registered"},{"namespace":"Microsoft.Insights","registrationState":"Registered"},{"namespace":"Microsoft.KeyVault","registrationState":"Registered"},{"namespace":"Microsoft.ManagedIdentity","registrationState":"Registered"},{"namespace":"Microsoft.Network","registrationState":"Registered"},{"namespace":"Microsoft.OperationalInsights","registrationState":"Registered"},{"namespace":"Microsoft.PolicyInsights","registrationState":"Registered"},{"namespace":"Microsoft.Storage","registrationState":"Registered"}]'
  export PROVIDER_SHOW_STATE=Registering
  : >"$TOOL_LOG"
  run "$CLI" provision --yes --skip-postgres
  [ "$status" -eq 1 ]
  [[ "$output" == *'Azure did not confirm Microsoft.Authorization registration'* ]]
  ! grep -Eq '^azd env set|^azd provision --no-prompt|^az deployment group (create|start)' "$TOOL_LOG"
}

@test "deployed validation checks live resources and rejects failed provisioning state" {
  jq '.PROVISION_POSTGRES="false"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  run "$CLI" validate --deployed
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[0]}" = 'Deployed infrastructure checks passed.' ]
  [ "${lines[1]}" = 'Infrastructure validation passed.' ]
  [[ "${lines[2]}" =~ ^Total\ time:\ [0-9]+:[0-5][0-9]$ ]]
  [ "$(grep -c '^az resource show' "$TOOL_LOG")" -eq 18 ]
  ! grep -q '^az deployment group show --name postgres\|^azd env set\|^azd provision' "$TOOL_LOG"
  export RESOURCE_STATE=Failed
  run "$CLI" validate --deployed
  [ "$status" -eq 1 ]
  [[ "$output" == *'not successfully provisioned'* ]]
}

@test "deployed validation does not treat an interrupted PostgreSQL deployment as skipped" {
  export FAIL_METADATA=true FAIL_DEPLOYED_MODULE=postgres
  run "$CLI" provision --yes --no-progress --fix-key-vault-access=false
  [ "$status" -eq 1 ]
  [[ "$output" == *'denied secret-metadata access'* ]]
  jq -e '.PROVISION_POSTGRES == "true"' "$AZD_STATE"
  [ "$(grep '^provision phase=' "$TOOL_LOG")" = 'provision phase=false' ]

  run "$CLI" validate --deployed
  [ "$status" -eq 1 ]
  [[ "$output" == *'Checking the completed postgres deployment failed'* ]]

  run "$CLI" validate --deployed --skip-postgres
  [ "$status" -eq 0 ]
  [[ "$output" == *'Deployed infrastructure checks passed.'* ]]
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

@test "purge waits for group deletion and only purges matching vaults and Cognitive Services accounts" {
  export DELETED_VAULTS DELETED_COGNITIVE_ACCOUNTS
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
  DELETED_COGNITIVE_ACCOUNTS=$(jq -cn '
    def ai($name; $group; $loc; $tags):
      {name:$name,location:$loc,kind:"AIServices",
       id:("/subscriptions/11111111-1111-1111-1111-111111111111/providers/Microsoft.CognitiveServices/locations/" + $loc +
         "/resourceGroups/" + $group + "/deletedAccounts/" + $name),
       tags:$tags};
    [ai("ai-purge";"rg-fixture";"swedencentral";{environment:"test",project:"azethel"}),
     ai("ai-other-group";"rg-other";"swedencentral";{environment:"test",project:"azethel"}),
     ai("ai-other-env";"rg-fixture";"swedencentral";{environment:"other",project:"azethel"}),
     ai("ai-unrelated";"rg-fixture";"swedencentral";{environment:"test",project:"other"}),
     ai("ai-untagged";"rg-fixture";"swedencentral";null)]')
  run "$CLI" deprovision --purge
  [ "$status" -eq 2 ]
  ! grep -q 'group delete\|list-deleted\|keyvault purge\|cognitiveservices account purge' "$TOOL_LOG"
  run "$CLI" deprovision --purge --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *'kv-protected remains soft-deleted'* && "$output" == *'Purged Key Vault kv-purge'* &&
     "$output" == *'Purged Cognitive Services/Foundry account ai-purge'* ]]
  [ "$(grep '^az keyvault purge' "$TOOL_LOG")" = \
    'az keyvault purge --name kv-purge --location northeurope --subscription 11111111-1111-1111-1111-111111111111 --output none --only-show-errors' ]
  [ "$(grep '^az cognitiveservices account purge' "$TOOL_LOG")" = \
    'az cognitiveservices account purge --name ai-purge --resource-group rg-fixture --location swedencentral --subscription 11111111-1111-1111-1111-111111111111 --output none --only-show-errors' ]
  awk '/az group exists/ { verify=NR } /az keyvault list-deleted/ { kv_list=NR } /az keyvault purge/ { kv_purge=NR }
    /az cognitiveservices account list-deleted/ { ai_list=NR } /az cognitiveservices account purge/ { ai_purge=NR }
    END { exit !(verify && verify < kv_list && kv_list < kv_purge && verify < ai_list && ai_list < ai_purge) }' "$TOOL_LOG"
}

@test "purge can retry with the group already absent and fails closed on unknown metadata" {
  touch "$TEST_ROOT/deleted"
  export DELETED_VAULTS='[{"name":"kv-fixture","properties":{"vaultId":"/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.KeyVault/vaults/kv-fixture","location":"westeurope","tags":{"project":"azethel","environment":"test"}}}]'
  run "$CLI" deprovision --purge --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *'no vaults were purged'* ]]
  ! grep -q 'group delete\|keyvault purge\|cognitiveservices account purge' "$TOOL_LOG"
  DELETED_VAULTS=$(jq -c '.[0].properties.purgeProtectionEnabled=false' <<<"$DELETED_VAULTS")
  export DELETED_COGNITIVE_ACCOUNTS='[{"name":"ai-fixture","location":"sweden central","id":"/subscriptions/11111111-1111-1111-1111-111111111111/providers/Microsoft.CognitiveServices/locations/swedencentral/resourceGroups/rg-fixture/deletedAccounts/ai-fixture","tags":{"project":"azethel","environment":"test"}}]'
  run "$CLI" deprovision --purge --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *'no Cognitive Services/Foundry accounts were purged'* ]]
  ! grep -q 'cognitiveservices account purge' "$TOOL_LOG"
  DELETED_COGNITIVE_ACCOUNTS='[{"name":"ai-fixture","location":"swedencentral","id":"/subscriptions/11111111-1111-1111-1111-111111111111/providers/Microsoft.CognitiveServices/locations/swedencentral/resourceGroups/rg-fixture/deletedAccounts/ai-fixture","tags":{"project":"azethel","environment":"test"}}]'
  run "$CLI" deprovision --purge --yes --verbose
  [ "$status" -eq 0 ]
  [[ "$output" == *'Purged Key Vault kv-fixture'* &&
     "$output" == *'Purged Cognitive Services/Foundry account ai-fixture'* &&
     "$output" == *'Permanently purge deleted Cognitive Services/Foundry account ( --name=ai-fixture --subscription=11111111-1111-1111-1111-111111111111)'* ]]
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

@test "skip-postgres omits the database secret but still syncs the Foundry key" {
  jq '.POSTGRES_VERSION="bad" | .POSTGRES_SKU_NAME="bad/sku" | .POSTGRES_SKU_TIER="bad" |
    .POSTGRES_ADMIN_PASSWORD="akvs://11111111-1111-1111-1111-111111111111/vault/key"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  run "$CLI" provision --yes --skip-postgres
  [ "$status" -eq 0 ]
  [ "$(grep '^provision phase=' "$TOOL_LOG")" = 'provision phase=false' ]
  grep -q '^postgres params=16,Standard_B2s,Burstable secret=$' "$TOOL_LOG"
  jq -e '.POSTGRES_VERSION == "bad" and .POSTGRES_SKU_NAME == "bad/sku" and .POSTGRES_SKU_TIER == "bad" and
    .POSTGRES_ADMIN_PASSWORD == "akvs://11111111-1111-1111-1111-111111111111/vault/key"' "$AZD_STATE"
  grep -q '^az keyvault secret set .*--name ai-provider-api-key' "$TOOL_LOG"
  ! grep -q '^az keyvault secret set .*--name postgres-admin-password' "$TOOL_LOG"
  [ ! -e "$VAULT_SECRET" ]
  [ "$(cat "$AI_VAULT_SECRET")" = fixture-model-api-key ]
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

@test "disabling vault repair stops on metadata denial before any mutations" {
  jq '.KEY_VAULT_NAME="kv-fixture"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  export FAIL_METADATA=true

  run "$CLI" provision --yes --fix-key-vault-access=false

  [ "$status" -eq 1 ]
  [[ "$output" == *'Key Vault kv-fixture denied secret-metadata access'* && "$output" == *'Omit --fix-key-vault-access=false'* ]]
  grep -q '^az keyvault secret list ' "$TOOL_LOG"
  ! grep -Eq '^az (role assignment create|keyvault set-policy|group create|deployment group (create|start)|provider register)|^azd (env set|provision)' "$TOOL_LOG"
  [ ! -e "$VAULT_SECRET" ]
}

@test "default Key Vault RBAC repair uses the deployer rather than the AKS admin and waits for access" {
  jq '.KEY_VAULT_NAME="kv-fixture" | .AKS_CLUSTER_ADMIN_PRINCIPAL_ID="aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  export FAIL_METADATA=true DELAY_VAULT_GRANT=true
  cat >"$TOOLS/sleep" <<'STUB'
#!/usr/bin/env bash
printf 'sleep %s\n' "$*" >>"$TOOL_LOG"
STUB
  chmod +x "$TOOLS/sleep"

  run "$CLI" provision --yes

  [ "$status" -eq 0 ]
  [[ "$output" == *'Waiting for Key Vault permissions to propagate'*'Key Vault access repaired for provisioning identity 33333333-3333-3333-3333-333333333333'* ]]
  role_command=$(grep '^az role assignment create ' "$TOOL_LOG")
  [[ "$role_command" == "az role assignment create --assignee-object-id 33333333-3333-3333-3333-333333333333 --assignee-principal-type User --role Key Vault Secrets Officer --scope /subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.KeyVault/vaults/kv-fixture --subscription 11111111-1111-1111-1111-111111111111 --output json --only-show-errors" ]]
  awk '/^az role assignment create/ { grant=NR } /^sleep / { wait=NR }
    /^az keyvault secret list/ { last_check=NR } /^azd provision/ { deploy=NR }
    END { exit !(grant && grant < wait && wait < last_check && last_check < deploy) }' "$TOOL_LOG"
  [ -s "$VAULT_SECRET" ]
}

@test "legacy Key Vault access-policy repair still requires opt-in and grants only secret get list and set" {
  jq '.KEY_VAULT_NAME="kv-fixture"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  export FAIL_METADATA=true VAULT_RBAC=false METADATA_ERROR='The user does not have secrets list permission on key vault'

  run "$CLI" provision --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *'For this access-policy vault, opt in with --fix-key-vault-access'* ]]
  ! grep -Eq '^az (role assignment create|keyvault set-policy)|^azd (env set|provision)' "$TOOL_LOG"

  run "$CLI" provision --yes --fix-key-vault-access

  [ "$status" -eq 0 ]
  grep -q '^az keyvault set-policy --subscription 11111111-1111-1111-1111-111111111111 --name kv-fixture --object-id 33333333-3333-3333-3333-333333333333 --secret-permissions get list set ' "$TOOL_LOG"
  ! grep -q '^az role assignment create ' "$TOOL_LOG"
  [ -s "$VAULT_SECRET" ]
}

@test "Key Vault firewall denial gives network guidance without attempting an RBAC repair" {
  jq '.KEY_VAULT_NAME="kv-fixture"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  export FAIL_METADATA=true METADATA_ERROR='ForbiddenByFirewall: client address is not authorized'

  run "$CLI" provision --yes

  [ "$status" -eq 1 ]
  [[ "$output" == *"rejected this machine's network path"* && "$output" == *'RBAC changes will not fix a network denial'* ]]
  ! grep -q '^az role assignment create\|^az keyvault set-policy ' "$TOOL_LOG"
  [ ! -e "$VAULT_SECRET" ]
}

@test "default Key Vault repair requires confirmation before granting access" {
  jq '.KEY_VAULT_NAME="kv-fixture"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  export FAIL_METADATA=true

  run "$CLI" provision

  [ "$status" -eq 2 ]
  [[ "$output" == *'grants Key Vault Secrets Officer at this vault only'*'rerun with --yes to confirm'* ]]

  setup_target_prompts
  export CONFIRM_TARGETS=false
  run env TERM=xterm-256color script -qec '"$CLI" provision --no-progress' /dev/null
  [ "$status" -eq 130 ]
  grep -Fq 'Grant provisioning identity 33333333-3333-3333-3333-333333333333 secret access on Key Vault kv-fixture' "$PROMPT_LOG"
  ! grep -Eq '^az (role assignment create|keyvault set-policy)|^azd provision' "$TOOL_LOG"
  [ ! -e "$VAULT_SECRET" ]
}

@test "default Key Vault repair refuses to grant permissions outside the selected group" {
  jq '.KEY_VAULT_NAME="kv-fixture"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  export FAIL_METADATA=true VAULT_RESOURCE_GROUP=rg-other

  run "$CLI" provision --yes

  [ "$status" -eq 1 ]
  [[ "$output" == *'Key Vault kv-fixture is not in the selected resource group rg-fixture'* ]]
  ! grep -Eq '^az (role assignment create|keyvault set-policy)|^azd (env set|provision)' "$TOOL_LOG"
  [ ! -e "$VAULT_SECRET" ]
}

@test "subscription preflight collects independent regional blockers before creating a group" {
  export GROUP_MISSING=true FAIL_POSTGRES_SKU=true RESTRICT_REGION=swedencentral
  run "$CLI" provision --create-resource-group --location swedencentral --yes
  [ "$status" -eq 2 ]
  [[ "$output" == *'app node SKU'* && "$output" == *'PostgreSQL regional SKU'* ]]
  ! grep -Eq '^az group create|^azd (env set|provision)' "$TOOL_LOG"
}

@test "group preflight collects deleting group and matching retained vault blockers" {
  export GROUP_STATE=Deleting
  export DELETED_VAULTS='[{"properties":{"vaultId":"/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.KeyVault/vaults/kv-old","tags":{"project":"azethel","environment":"test"}}}]'
  run "$CLI" provision --yes --skip-postgres
  [ "$status" -eq 2 ]
  [[ "$output" == *'FAIL resource group: Deleting'* && "$output" == *'FAIL soft-deleted Key Vault'* ]]
  ! grep -Eq '^az deployment group validate|^azd (env set|provision)' "$TOOL_LOG"

  unset GROUP_STATE DELETED_VAULTS
  export GROUP_SHOW_NOT_FOUND=true
  run "$CLI" provision --yes --skip-postgres
  [ "$status" -eq 2 ]
  [[ "$output" == *'FAIL resource group: rg-fixture does not exist.'*'--create-resource-group'* ]]
  ! grep -Eq '^az deployment group validate|^azd (env set|provision)' "$TOOL_LOG"
}

@test "unrelated retained vaults do not block provisioning" {
  export DELETED_VAULTS='[{"properties":{"vaultId":"/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-other/providers/Microsoft.KeyVault/vaults/kv-old","tags":{"project":"azethel","environment":"other"}}}]'
  run "$CLI" provision --yes --skip-postgres
  [ "$status" -eq 0 ]
}

@test "retained vault conflicts never silently abandon a selected deployment" {
  export DELETED_VAULTS='[{"properties":{"vaultId":"/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.KeyVault/vaults/kv-old","tags":{"project":"azethel","environment":"test"}}}]'
  cp "$AZD_STATE" "$TEST_ROOT/before.json"
  run "$CLI" provision --create-resource-group --yes --skip-postgres
  [ "$status" -eq 2 ]
  [[ "$output" == *'FAIL soft-deleted Key Vault'* && "$output" == *'finish this lifetime with ./azethel deprovision'* ]]
  cmp "$AZD_STATE" "$TEST_ROOT/before.json"
  ! grep -Eq '^az group create|^az keyvault (recover|purge)|^azd (env set|provision)' "$TOOL_LOG"
}

@test "new deployment lifetimes avoid retained names and retries keep their target" {
  export GROUP_MISSING=true
  run "$CLI" provision --create-resource-group --yes --skip-postgres
  [ "$status" -eq 0 ]
  local first_group next_group
  first_group=$(jq -r .AZURE_RESOURCE_GROUP "$AZD_STATE")
  [[ "$first_group" =~ ^rg-ethel-[a-f0-9]{8}$ ]]
  export FAIL_PROVISION=true
  run "$CLI" provision --create-resource-group --yes --skip-postgres
  [ "$status" -eq 1 ]
  [ "$(jq -r .AZURE_RESOURCE_GROUP "$AZD_STATE")" = "$first_group" ]
  [ "$(grep -c '^az group create ' "$TOOL_LOG")" -eq 1 ]
  unset FAIL_PROVISION
  run "$CLI" deprovision --yes
  [ "$status" -eq 0 ]
  jq -e --arg group "$first_group" '.AZURE_RESOURCE_GROUP == $group and
    .KEY_VAULT_NAME == "" and .AZETHEL_PENDING_RESOURCE_GROUP == ""' "$AZD_STATE"
  export DELETED_VAULTS
  DELETED_VAULTS=$(jq -nc --arg group "$first_group" '[{properties:{
    vaultId:("/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/" + $group + "/providers/Microsoft.KeyVault/vaults/kv-old"),
    purgeProtectionEnabled:true,tags:{project:"azethel",environment:"test"}}}]')
  run "$CLI" provision --create-resource-group --yes --skip-postgres
  [ "$status" -eq 0 ]
  next_group=$(jq -r .AZURE_RESOURCE_GROUP "$AZD_STATE")
  [[ "$next_group" =~ ^rg-ethel-[a-f0-9]{8}$ && "$next_group" != "$first_group" ]]
  [ "$(grep -c '^az group create ' "$TOOL_LOG")" -eq 2 ]
  ! grep -Eq '^az keyvault (purge|recover)' "$TOOL_LOG"
}

@test "failed group creation retains the pending lifetime and clears obsolete deployment outputs" {
  export GROUP_MISSING=true FAIL_GROUP_CREATE=true
  jq '.KEY_VAULT_NAME="kv-old" | .POSTGRES_ADMIN_PASSWORD="akvs://11111111-1111-1111-1111-111111111111/kv-old/postgres-admin-password" |
    .AKS_CLUSTER_NAME="aks-old"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  run "$CLI" provision --create-resource-group --yes --skip-postgres
  [ "$status" -eq 1 ]
  local pending_group
  pending_group=$(jq -r .AZURE_RESOURCE_GROUP "$AZD_STATE")
  jq -e --arg group "$pending_group" '.AZETHEL_PENDING_RESOURCE_GROUP == $group and
    .KEY_VAULT_NAME == "" and .POSTGRES_ADMIN_PASSWORD == "" and .AKS_CLUSTER_NAME == ""' "$AZD_STATE"
  run "$CLI" provision --create-resource-group --project-prefix another --yes --skip-postgres
  [ "$status" -eq 1 ]
  [ "$(jq -r .AZURE_RESOURCE_GROUP "$AZD_STATE")" = "$pending_group" ]
  unset FAIL_GROUP_CREATE
  run "$CLI" provision --create-resource-group --yes --skip-postgres
  [ "$status" -eq 0 ]
  jq -e --arg group "$pending_group" '.AZURE_RESOURCE_GROUP == $group and .AZETHEL_PENDING_RESOURCE_GROUP == ""' "$AZD_STATE"
  [ "$(grep '^az group create ' "$TOOL_LOG" | sort -u | wc -l)" -eq 1 ]
}

@test "a group created before a client failure is reused rather than abandoned" {
  export GROUP_MISSING=true FAIL_GROUP_CREATE=true CREATE_BEFORE_FAILURE=true
  run "$CLI" provision --create-resource-group --yes --skip-postgres
  [ "$status" -eq 1 ]
  local pending_group
  pending_group=$(jq -r .AZURE_RESOURCE_GROUP "$AZD_STATE")
  jq -e --arg group "$pending_group" '.AZETHEL_PENDING_RESOURCE_GROUP == $group' "$AZD_STATE"
  unset FAIL_GROUP_CREATE CREATE_BEFORE_FAILURE
  run "$CLI" provision --create-resource-group --yes --skip-postgres
  [ "$status" -eq 0 ]
  jq -e --arg group "$pending_group" '.AZURE_RESOURCE_GROUP == $group and .AZETHEL_PENDING_RESOURCE_GROUP == ""' "$AZD_STATE"
  [ "$(grep -c '^az group create ' "$TOOL_LOG")" -eq 1 ]
}

@test "missing vaults report lifecycle guidance without renaming or recovery" {
  jq '.KEY_VAULT_NAME="kv-missing"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  cp "$AZD_STATE" "$TEST_ROOT/before.json"
  export FAIL_METADATA=true METADATA_ERROR=VaultNotFound
  run "$CLI" provision --create-resource-group --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *'finish this lifetime with ./azethel deprovision'* && "$output" != *--recover-key-vault* ]]
  cmp "$AZD_STATE" "$TEST_ROOT/before.json"
  ! grep -Eq '^az group create|^az keyvault (purge|recover)|^azd (env set|provision)' "$TOOL_LOG"
}

@test "failed target persistence and unknown group existence never create or switch groups" {
  cp "$AZD_STATE" "$TEST_ROOT/before.json"
  export GROUP_MISSING=true FAIL_SAVE_TARGET=true
  run "$CLI" provision --create-resource-group --yes --skip-postgres
  [ "$status" -eq 1 ]
  cmp "$AZD_STATE" "$TEST_ROOT/before.json"
  unset FAIL_SAVE_TARGET
  export GROUP_EXISTS_RESPONSE='true false'
  run "$CLI" provision --create-resource-group --yes --skip-postgres
  [ "$status" -eq 1 ]
  cmp "$AZD_STATE" "$TEST_ROOT/before.json"
  unset GROUP_EXISTS_RESPONSE
  export FAIL_GROUP_EXISTS=true
  run "$CLI" provision --create-resource-group --yes --skip-postgres
  [ "$status" -eq 1 ]
  cmp "$AZD_STATE" "$TEST_ROOT/before.json"
  ! grep -Eq '^az group create|^azd provision' "$TOOL_LOG"
}

@test "a pending target mismatch or generated name collision never adopts another group" {
  jq '.AZETHEL_PENDING_RESOURCE_GROUP="rg-unfinished"' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  run "$CLI" provision --create-resource-group --yes --skip-postgres
  [ "$status" -eq 2 ]
  [[ "$output" == *'no group was abandoned'* ]]
  jq 'del(.AZURE_RESOURCE_GROUP,.AZETHEL_PENDING_RESOURCE_GROUP)' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  export GROUP_EXISTS_RESPONSE=true
  run "$CLI" provision --create-resource-group --yes --skip-postgres
  [ "$status" -eq 2 ]
  [[ "$output" == *'no existing group was adopted'* ]]
  ! grep -Eq '^az group create|^azd (env set|provision)' "$TOOL_LOG"
}

@test "compiled infrastructure gates workload modules on provisionBootstrapOnly while keeping shared unconditional" {
  command -v bicep >/dev/null || skip "Standalone Bicep CLI is required for template regression checks."
  run bicep build "$TEST_ROOT/infra/main.bicep" --stdout
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | jq -e '
    . as $root |
    ([$root.resources[] | select(.name == "shared")] | length == 1 and (.[0] | has("condition") | not)) and
    (["network","identities","foundry","aks","postgres"] | all(. as $mod |
      any($root.resources[]; .name == $mod and (.condition | strings | contains("deployWorkloadInfra"))))) and
    ([$root.resources[] | select(.type == "Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials")] |
      length == 2 and all(.[]; .condition | strings | contains("deployWorkloadInfra")))
  '
  jq -e '.parameters.provisionBootstrapOnly.value == "${PROVISION_BOOTSTRAP_ONLY}" and
    .parameters.enableManagedHttps.value == "${ENABLE_MANAGED_HTTPS}" and
    .parameters.grantFoundryUserRole.value == "${GRANT_FOUNDRY_USER_ROLE}"' "$TEST_ROOT/infra/main.parameters.json"
}

@test "provision registers managed-domain preview, enables declarative ingress, and merges PostgreSQL extensions idempotently" {
  export FEATURE_STATE=NotRegistered
  run "$CLI" provision --yes --no-progress
  [ "$status" -eq 0 ]
  [[ "$output" == *'Infrastructure provisioning completed.'* ]]
  [ "$(grep -c '^az feature register --namespace Microsoft.ContainerService --name DefaultDomainPreview ' "$TOOL_LOG")" -eq 1 ]
  [ "$(grep -c '^az provider register --namespace Microsoft.ContainerService ' "$TOOL_LOG")" -eq 1 ]
  grep -q '^az postgres flexible-server parameter set --name azure.extensions --value hstore,vector,uuid-ossp ' "$TOOL_LOG"
  grep -q '^managed HTTPS=true$' "$TOOL_LOG"
  grep -q '^az aks show --name aks-fixture ' "$TOOL_LOG"
  jq -e '.parameters.enableManagedHttps.value == true' "$TEST_ROOT/validated-parameters.json"
  jq -e '.ENABLE_MANAGED_HTTPS == "true"' "$AZD_STATE"
  [ "$(cat "$TEST_ROOT/postgres-extensions")" = 'hstore,vector,uuid-ossp' ]

  : >"$TOOL_LOG"
  run "$CLI" provision --yes --no-progress
  [ "$status" -eq 0 ]
  [ "$(grep -c '^az postgres flexible-server parameter set ' "$TOOL_LOG" || true)" -eq 0 ]
  [ "$(grep -c '^az feature register ' "$TOOL_LOG" || true)" -eq 0 ]
}

@test "AKS ingress verification accepts ARM casing but rejects a disabled Istio implementation" {
  export AKS_INGRESS_STYLE=arm
  run "$CLI" provision --yes --no-progress --skip-postgres
  [ "$status" -eq 0 ]
  [[ "$output" == *'Infrastructure provisioning completed.'* ]]

  export AKS_INGRESS_STYLE=cli AKS_ISTIO_MODE=Disabled
  run "$CLI" provision --yes --no-progress --skip-postgres
  [ "$status" -eq 1 ]
  [[ "$output" == *'AKS did not confirm the requested managed HTTPS, Gateway API and Istio application-routing configuration.'* ]]
  [[ "$output" != *'Infrastructure provisioning completed.'* ]]
}

@test "Foundry User role is granted by default and can be skipped for an environment" {
  run "$CLI" provision --yes --no-progress --skip-postgres --skip-foundry-user-role
  [ "$status" -eq 0 ]
  jq -e '.parameters.grantFoundryUserRole.value == false' "$TEST_ROOT/validated-parameters.json"
  jq -e '.GRANT_FOUNDRY_USER_ROLE == "false"' "$AZD_STATE"
  ! grep -q '^az role assignment delete ' "$TOOL_LOG"
  ! grep -q '^az role assignment list ' "$TOOL_LOG"

  run "$CLI" provision --yes --no-progress --skip-postgres
  [ "$status" -eq 0 ]
  jq -e '.parameters.grantFoundryUserRole.value == true' "$TEST_ROOT/validated-parameters.json"
  jq -e '.GRANT_FOUNDRY_USER_ROLE == "true"' "$AZD_STATE"
}

@test "explicit Foundry User removal deletes only the deployer assignment on the project" {
  export FOUNDRY_PROJECT_ID='/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.CognitiveServices/accounts/ai-fixture/projects/ethel'
  export ROLE_ASSIGNMENT_PRESENT=true
  run "$CLI" provision --yes --no-progress --skip-postgres --remove-foundry-user-role
  [ "$status" -eq 0 ]
  jq -e '.parameters.grantFoundryUserRole.value == false' "$TEST_ROOT/validated-parameters.json"
  grep -q '^az role assignment list --scope /subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.CognitiveServices/accounts/ai-fixture/projects/ethel ' "$TOOL_LOG"
  grep -q '^az role assignment delete --ids /subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.CognitiveServices/accounts/ai-fixture/projects/ethel/providers/Microsoft.Authorization/roleAssignments/aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa ' "$TOOL_LOG"
  [[ "$output" == *'Removed the deployment identity project-scoped Foundry User assignment.'* ]]
}

@test "explicit Foundry User removal is idempotent when no project assignment exists" {
  export FOUNDRY_PROJECT_ID='/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.CognitiveServices/accounts/ai-fixture/projects/ethel'
  run "$CLI" provision --yes --no-progress --skip-postgres --remove-foundry-user-role
  [ "$status" -eq 0 ]
  [[ "$output" == *'No matching project-scoped Foundry User assignment exists; nothing was removed.'* ]]
  ! grep -q '^az role assignment delete ' "$TOOL_LOG"
}

@test "Foundry User removal requires confirmation before provisioning or role changes" {
  export FOUNDRY_PROJECT_ID='/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-fixture/providers/Microsoft.CognitiveServices/accounts/ai-fixture/projects/ethel'
  run "$CLI" provision --no-progress --skip-postgres --remove-foundry-user-role
  [ "$status" -eq 2 ]
  [[ "$output" == *'remove the deployment identity project-scoped Foundry User assignment'* ]]
  [[ "$output" == *'rerun with --yes to confirm'* ]]
  ! grep -q '^azd provision ' "$TOOL_LOG"
  ! grep -q '^az role assignment delete ' "$TOOL_LOG"
}

@test "provision waits for in-flight Azure deployments and retries transient transport and Foundry key errors" {
  cat >"$TOOLS/sleep" <<'STUB'
#!/usr/bin/env bash
printf 'wait %s\n' "$1" >>"$TOOL_LOG"
STUB
  chmod +x "$TOOLS/sleep"
  export ACTIVE_DEPLOYMENTS_COUNT=2
  export TRANSIENT_PROVISION_FAILURES=1
  export PROVISION_STDERR="DeploymentActive: Post https://management.azure.com: unexpected EOF"
  export TRANSIENT_AI_KEY_FAILURES=1
  run "$CLI" provision --yes --no-progress --skip-postgres
  [ "$status" -eq 0 ]
  [[ "$output" == *'Waiting for in-flight Azure deployment(s) (aks, postgres) to finish...'* ]]
  [[ "$output" == *'retrying provisioning in 30s (attempt 2/4)'* ]]
  [[ "$output" == *'Foundry account still settling; retrying key sync in 10s (attempt 2/4).'* ]]
  [[ "$output" == *'Infrastructure provisioning completed.'* ]]
  [ "$(grep -c '^wait 15$' "$TOOL_LOG")" -eq 2 ]
  [ "$(grep -c '^wait 30$' "$TOOL_LOG")" -eq 1 ]
  [ "$(grep -c '^wait 10$' "$TOOL_LOG")" -eq 1 ]
  [ "$(grep -c '^azd provision --no-prompt$' "$TOOL_LOG")" -eq 2 ]
  [ "$(cat "$AI_VAULT_SECRET")" = fixture-model-api-key ]
}

@test "provision reconciles missing azd outputs from Azure module deployments and fails closed on missing outputs" {
  export OMIT_POSTGRES_OUTPUTS=true
  run "$CLI" provision --yes --no-progress
  [ "$status" -eq 0 ]
  jq -e '.POSTGRES_SERVER_NAME == "pg-fixture" and
    .POSTGRES_FQDN == "pg-fixture.postgres.database.azure.com" and
    .KEY_VAULT_NAME == "kv-fixture" and
    .AI_ACCOUNT_NAME == "ai-fixture"' "$AZD_STATE"
  grep -q '^azd --cwd .* env set POSTGRES_SERVER_NAME=pg-fixture POSTGRES_FQDN=pg-fixture.postgres.database.azure.com --environment test --no-prompt$' "$TOOL_LOG"

  : >"$TOOL_LOG"
  jq 'del(.POSTGRES_SERVER_NAME, .POSTGRES_FQDN)' "$AZD_STATE" >"$AZD_STATE.next"
  mv "$AZD_STATE.next" "$AZD_STATE"
  export MISSING_MODULE_OUTPUT=fqdn
  run "$CLI" provision --yes --no-progress
  [ "$status" -eq 1 ]
  [[ "$output" == *'The postgres deployment is missing the expected fqdn output.'* ]]
  [[ "$output" != *'Infrastructure provisioning completed.'* ]]
}

@test "[heavy] failed core provisioning and metadata permissions never proceed to PostgreSQL or generate secrets" {
  export FAIL_PROVISION=true
  run "$CLI" provision --yes
  [ "$status" -eq 1 ]
  ! grep -q 'keyvault secret\|phase=true' "$TOOL_LOG"
  unset FAIL_PROVISION
  : >"$TOOL_LOG"
  export FAIL_METADATA=true FAIL_ROLE_ASSIGNMENT=true
  run "$CLI" provision --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *'Could not assign Key Vault Secrets Officer'*'Have an administrator'* ]]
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
  ! grep -q 'keyvault secret set .*--name postgres-admin-password \|phase=false' "$TOOL_LOG"
  [ "$(cat "$AI_VAULT_SECRET")" = fixture-model-api-key ]
}
