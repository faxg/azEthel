#!/usr/bin/env bats
load test_helper

setup() {
  setup_cli
  export AZD_VALUES=$'AZURE_ENV_NAME="fixture"\nAZURE_SUBSCRIPTION_ID="22222222-2222-2222-2222-222222222222"\nAZURE_TENANT_ID="33333333-3333-3333-3333-333333333333"\nAZURE_RESOURCE_GROUP="rg-fixture"\nAKS_CLUSTER_NAME="aks-fixture"'
  export AKS_CLUSTER_NAME=aks-from-shell
}

@test "deploy help and completion show the workload-only CLI entry point" {
  run "$CLI" deploy --help
  [ "$status" -eq 0 ]
  [[ "$output" == *'./azethel deploy --check'* ]]
  [[ "$output" == *'billable workload deployment'* ]]
  [[ "$output" == *'does not repair Azure infrastructure prerequisites'* ]]
  [[ "$output" == *'--reset-admin-password'* && "$output" == *'--admin-password-file'* ]]
  run "$CLI" completion bash
  [ "$status" -eq 0 ]
  [[ "$output" == *'deploy'* && "$output" == *'--check'* && "$output" == *'--reset-admin-password'* ]]
  [ ! -e "$TOOL_LOG" ]
}

@test "deploy admin overrides reject insecure files and unsafe option combinations" {
  run "$CLI" deploy --check --admin-password-file /tmp/admin
  [ "$status" -eq 2 ]
  [[ "$output" == *'read-only --check'* ]]
  run "$CLI" deploy --reset-admin-password --app-ref foo
  [ "$status" -eq 2 ]
  [[ "$output" == *'without --check or source ref options'* ]]
  run "$CLI" deploy --admin-password-file relative
  [ "$status" -eq 2 ]
  [[ "$output" == *'absolute path'* ]]
  [ ! -e "$TOOL_LOG" ]
}

@test "first release creates a random admin secret once and reuses it on retry" {
  run bash -c '
    set -euo pipefail
    root=$TEST_ROOT work=$BATS_TEST_TMPDIR admin_password_file=""
    source "$root/scripts/commands/deploy.sh"
    die() { printf "%s\n" "$2" >&2; exit "$1"; }
    require() { command -v "$1" >/dev/null; }
    declare -A env_values=(
      [AZURE_SUBSCRIPTION_ID]=22222222-2222-2222-2222-222222222222
      [AZURE_ENV_NAME]=fixture [KEY_VAULT_NAME]=fixturevault
    )
    printf "ethelapp-admin-password\n" >"$work/deploy-app-admin-secret"
    printf "[]\n" >"$work/deploy-secrets.json"
    deploy_run() {
      local arg previous=""
      printf "%s\n" "$1 $4 $5 $6" >>"$work/actions"
      if [[ "$1" == "Storing the initial App admin password" ]]; then
        for arg in "$@"; do
          if [[ "$previous" == "--file" ]]; then
            [[ $(stat -c %a "$arg") == 600 && $(wc -c <"$arg") -ge 32 ]]
          fi
          previous=$arg
        done
      fi
    }
    deploy_save_admin_reference() {
      printf "saved %s\n" "$1" >>"$work/actions"
      env_values[ETHELAPP_ADMIN_PASSWORD]="akvs://22222222-2222-2222-2222-222222222222/fixturevault/$1"
    }
    deploy_prepare_admin
    printf "[{\"name\":\"ethelapp-admin-password\",\"enabled\":true}]\n" >"$work/deploy-secrets.json"
    deploy_prepare_admin
    [[ $(grep -c "Storing the initial App admin password" "$work/actions") == 1 ]]
    [[ $(grep -c "saved ethelapp-admin-password" "$work/actions") == 1 ]]
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *'PASS - App admin password'* ]]
}

@test "operator override is read from a private file and never passed as a value" {
  export ADMIN_FILE="$BATS_TEST_TMPDIR/operator-admin"
  printf '%s' 'operator-only secret!' >"$ADMIN_FILE"
  chmod 600 "$ADMIN_FILE"
  run bash -c '
    set -euo pipefail
    root=$TEST_ROOT work=$BATS_TEST_TMPDIR admin_password_file=$ADMIN_FILE
    source "$root/scripts/commands/deploy.sh"
    die() { printf "%s\n" "$2" >&2; exit "$1"; }
    copy=$(deploy_admin_password_file)
    [[ "$copy" != "$ADMIN_FILE" && $(stat -c %a "$copy") == 600 ]]
    cmp -s "$copy" "$ADMIN_FILE"
    chmod 644 "$ADMIN_FILE"
    deploy_admin_password_file
  '
  [ "$status" -eq 2 ]
  [[ "$output" == *'must not be accessible to group or other users'* ]]
  [[ "$output" != *'operator-only secret!'* ]]
}

mock_admin_reset() {
  FAIL_DURABLE=${1:-false} FAIL_JOB=${2:-false} bash -c '
    set -euo pipefail
    root=$TEST_ROOT work=$BATS_TEST_TMPDIR admin_password_file="" yes=true
    source "$root/scripts/commands/deploy.sh"
    die() { printf "%s\n" "$2" >&2; exit "$1"; }
    require() { command -v "$1" >/dev/null; }
    declare -A env_values=(
      [AZURE_SUBSCRIPTION_ID]=22222222-2222-2222-2222-222222222222
      [AZURE_ENV_NAME]=fixture [KEY_VAULT_NAME]=fixturevault
      [AZURE_RESOURCE_GROUP]=rg-fixture [AKS_CLUSTER_NAME]=aks-fixture
      [ACR_LOGIN_SERVER]=fixtureacr.azurecr.io
      [ETHELAPP_ADMIN_PASSWORD]=akvs://22222222-2222-2222-2222-222222222222/fixturevault/ethelapp-admin-password
      [BOOTSTRAP_IDENTITY_CLIENT_ID]=44444444-4444-4444-4444-444444444444
      [AZURE_TENANT_ID]=33333333-3333-3333-3333-333333333333
      [POSTGRES_FQDN]=fixture-postgres.postgres.database.azure.com
      [AI_ACCOUNT_ENDPOINT]=https://fixture-ai.openai.azure.com/
      [AI_EMBEDDING_DEPLOYMENT_NAME]=embedding [AI_INFERENCE_DEPLOYMENT_NAME]=chat
    )
    printf "ethelapp-admin-password\n" >"$work/deploy-app-admin-secret"
    printf "principal\n" >"$work/deploy-bootstrap-identity"
    deploy_kube() {
      case "$1" in
        "Checking the deployed App release")
          jq -n --arg app "{\"image\":\"fixtureacr.azurecr.io/ethelapp@sha256:$(printf a%.0s {1..64})\"}" \
            --arg flow "{\"image\":\"fixtureacr.azurecr.io/ethelflow@sha256:$(printf b%.0s {1..64})\"}" \
            "{data:{\"ethelapp.json\":\$app,\"ethelflow.json\":\$flow}}" >"$3" ;;
        "Checking deployed App readiness")
          jq -n --arg image "fixtureacr.azurecr.io/ethelapp@sha256:$(printf a%.0s {1..64})" \
            "{spec:{template:{spec:{containers:[{image:\$image}]}}},status:{readyReplicas:1}}" >"$3" ;;
        "Verifying release lock ownership")
          jq -n --arg owner "$(basename "$work")" \
            "{data:{owner:\$owner},metadata:{uid:\"lock\",resourceVersion:\"2\"}}" >"$3" ;;
      esac
      printf "kube %s\n" "$1" >>"$work/actions"
    }
    deploy_run() {
      local label=$1 dest=$3 previous="" arg
      printf "run %s\n" "$label" >>"$work/actions"
      if [[ "$label" == "Staging the new App admin password" ]]; then
        for arg in "$@"; do
          if [[ "$previous" == "--name" ]]; then
            staging=$arg
            printf "https://fixturevault.vault.azure.net/secrets/%s/%s\n" "$staging" "$(printf a%.0s {1..32})" >"$dest"
            break
          fi
          previous=$arg
        done
      fi
      if [[ "$label" == "Updating the durable App admin password" && "${FAIL_DURABLE:-false}" == true ]]; then
        RUN_ERROR="mock failure"
        return 1
      fi
    }
    deploy_apply() {
      if [[ "$1" == "Mounting the staged reset credential" ]]; then
        jq -e --arg staging "$staging" \
          ".spec.parameters.objects | contains(\"objectName: \" + \$staging + \"\\n    objectAlias: admin-password\")" "$2" >/dev/null
      fi
      printf "apply %s\n" "$1" >>"$work/actions"
    }
    deploy_job() {
      jq -e ".app_admin.spec.template.spec.containers[0].command[-1] == \"--reset-password\" and
        .app_admin.spec.template.spec.volumes[0].csi.volumeAttributes.secretProviderClass == \"ethelapp-admin-reset\"" \
        "$work/setup-jobs.json" >/dev/null
      printf "job %s\n" "$1" >>"$work/actions"
      [[ "${FAIL_JOB:-false}" != true ]] || die 1 "mock reset Job failed"
      printf "ethelapp-admin-reset-fixture\n" >"$work/admin-reset-job"
    }
    deploy_reset_admin
  '
}

@test "reset runs pinned App password reset before updating the durable secret" {
  run mock_admin_reset
  [ "$status" -eq 0 ]
  [[ "$output" == *'App admin password reset.'* ]]
  awk '/job app_admin/ {job=NR} /run Updating the durable/ {updated=NR}
       /kube Releasing the workload lock/ {unlock=NR}
       END {exit !(job < updated && updated < unlock)}' "$BATS_TEST_TMPDIR/actions"
}

@test "reset failure after the database Job retains the staged credential and release lock" {
  run mock_admin_reset true
  [ "$status" -eq 1 ]
  [[ "$output" == *'The App password changed, but updating ethelapp-admin-password in Key Vault failed.'* ]]
  [[ "$output" == *'remains in ethelapp-admin-reset-'* ]]
  grep -q '^job app_admin$' "$BATS_TEST_TMPDIR/actions"
  ! grep -Eq '^run Removing the staged reset credential|^kube Releasing the workload lock' "$BATS_TEST_TMPDIR/actions"
}

@test "reset Job failure never changes the durable admin secret" {
  run mock_admin_reset false true
  [ "$status" -eq 1 ]
  [[ "$output" == *'mock reset Job failed'* ]]
  grep -q '^run Staging the new App admin password$' "$BATS_TEST_TMPDIR/actions"
  ! grep -Eq '^run Updating the durable|^kube Releasing the workload lock' "$BATS_TEST_TMPDIR/actions"
}

@test "deploy check fails closed on incomplete saved targets without Azure mutations" {
  run "$CLI" deploy --check
  [ "$status" -eq 1 ]
  [[ "$output" == *'Workload preflight is blocked:'* ]]
  [[ "$output" == *'missing ACR_NAME'* ]]
  [[ "$output" != *'aks-from-shell'* ]]
  ! grep -Eq '^az (acr build|aks update|postgres flexible-server parameter set|keyvault secret set)|^azd .*env set |^kubectl (apply|create|delete)' "$TOOL_LOG"
  grep -q 'env get-values --environment fixture --no-prompt' "$TOOL_LOG"
  run "$CLI" deploy --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *'Workload preflight is blocked:'* ]]
  ! grep -Eq '^az acr build|^kubectl.*(apply|create|delete)' "$TOOL_LOG"
}

@test "managed domain check distinguishes query failure from an invalid domain" {
  run bash -c '
    set -euo pipefail
    root=$TEST_ROOT work=$BATS_TEST_TMPDIR
    source "$root/scripts/commands/deploy.sh"
    declare -A env_values=(
      [AKS_CLUSTER_NAME]=aks-fixture [AZURE_RESOURCE_GROUP]=rg-fixture
      [AZURE_SUBSCRIPTION_ID]=22222222-2222-2222-2222-222222222222
    )
    deploy_run() {
      [[ "$*" == *" --name aks-fixture --resource-group rg-fixture --subscription 22222222-2222-2222-2222-222222222222 "* ]]
      case "$scenario" in
        failure) RUN_ERROR="az exceeded its 60s time limit."; return 1 ;;
        invalid) : >"$3" ;;
        valid) printf "%s\n" "0123456789abcdef01234567.swedencentral.aksapp.io" >"$3" ;;
      esac
    }
    scenario=failure
    if deploy_check_managed_domain; then exit 1; fi
    printf "%s\n" "${deploy_blockers[@]}"
    deploy_blockers=()
    scenario=invalid
    if deploy_check_managed_domain; then exit 1; fi
    printf "%s\n" "${deploy_blockers[@]}"
    deploy_blockers=()
    scenario=valid
    deploy_check_managed_domain
    [[ ${#deploy_blockers[@]} == 0 ]]
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *'Cannot verify the managed aksapp.io domain: az exceeded its 60s time limit.'* ]]
  [[ "$output" == *'AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no az aks approuting defaultdomain show --name aks-fixture --resource-group rg-fixture --subscription 22222222-2222-2222-2222-222222222222 --query domainName --output tsv'* ]]
  [[ "$output" == *'AKS did not return a valid managed aksapp.io domain'* ]]
  [[ "$output" != *'domain is not enabled'* ]]
}

@test "deploy preflight rejects shared-key Blob Storage and missing configured Foundry models" {
  run bash -c '
    set -euo pipefail
    root=$TEST_ROOT
    source "$root/scripts/commands/deploy.sh"
    declare -A env_values=(
      [AZURE_ENV_NAME]=fixture
      [AZURE_SUBSCRIPTION_ID]=22222222-2222-2222-2222-222222222222
      [AZURE_TENANT_ID]=33333333-3333-3333-3333-333333333333
      [AZURE_RESOURCE_GROUP]=rg-fixture
      [AKS_CLUSTER_NAME]=aks-fixture
      [ACR_NAME]=fixtureacr
      [ACR_LOGIN_SERVER]=fixtureacr.azurecr.io
      [KEY_VAULT_NAME]=fixturevault
      [POSTGRES_SERVER_NAME]=fixture-postgres
      [POSTGRES_FQDN]=fixture-postgres.postgres.database.azure.com
      [STORAGE_ACCOUNT_NAME]=fixturestore
      [DOCUMENT_CONTAINER_NAME]=documents
      [BOOTSTRAP_IDENTITY_CLIENT_ID]=44444444-4444-4444-4444-444444444444
      [RUNTIME_IDENTITY_CLIENT_ID]=55555555-5555-5555-5555-555555555555
      [AI_ACCOUNT_NAME]=fixture-ai
      [AI_ACCOUNT_ENDPOINT]=https://fixture-ai.openai.azure.com/
      [AI_EMBEDDING_DEPLOYMENT_NAME]=ethel-embedding
      [AI_INFERENCE_DEPLOYMENT_NAME]=ethel-inference
      [ETHELAPP_ADMIN_PASSWORD]=akvs://22222222-2222-2222-2222-222222222222/fixturevault/ethelapp-admin-password
    )
    work=$BATS_TEST_TMPDIR
    admin_password_file="" check_deploy=true reset_admin=false
    deploy_run() {
      local label=$1 destination=$3
      case "$label" in
        "Verifying Azure CLI target")
          printf "%s\n" "{\"id\":\"22222222-2222-2222-2222-222222222222\",\"tenantId\":\"33333333-3333-3333-3333-333333333333\"}" >"$destination" ;;
        "Checking provisioned AKS cluster")
          printf "%s\n" "{\"id\":\"/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/rg-fixture/providers/Microsoft.ContainerService/managedClusters/aks-fixture\",\"state\":\"Succeeded\",\"power\":\"Running\",\"oidc\":true,\"workloadIdentity\":true,\"keyVaultCSI\":true,\"issuer\":\"https://issuer.example/\"}" >"$destination" ;;
        "Finding the workload identities")
          printf "%s\n" "[{\"clientId\":\"44444444-4444-4444-4444-444444444444\",\"name\":\"id-bootstrap\"},{\"clientId\":\"55555555-5555-5555-5555-555555555555\",\"name\":\"id-runtime\"}]" >"$destination" ;;
        "Verifying runtime federation"|"Verifying bootstrap federation")
          local identity=${label#Verifying }
          printf "{\"issuer\":\"https://issuer.example/\",\"audiences\":[\"api://AzureADTokenExchange\"],\"subject\":\"system:serviceaccount:ethel:ethel-%s\"}\n" "${identity% federation}" >"$destination" ;;
        "Checking PostgreSQL server")
          printf "%s\n" "{\"id\":\"/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/rg-fixture/providers/Microsoft.DBforPostgreSQL/flexibleServers/fixture-postgres\",\"state\":\"Ready\",\"publicAccess\":\"Disabled\",\"fqdn\":\"fixture-postgres.postgres.database.azure.com\"}" >"$destination" ;;
        "Checking PostgreSQL extension allowlist") printf "%s\n" "{\"value\":\"vector, UUID-OSSP\"}" >"$destination" ;;
        "Checking container registry")
          printf "%s\n" "{\"id\":\"/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/rg-fixture/providers/Microsoft.ContainerRegistry/registries/fixtureacr\",\"loginServer\":\"fixtureacr.azurecr.io\",\"adminUserEnabled\":false}" >"$destination" ;;
        "Checking Blob Storage account")
          printf "%s\n" "{\"id\":\"/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/rg-fixture/providers/Microsoft.Storage/storageAccounts/fixturestore\",\"allowSharedKeyAccess\":true,\"blobEndpoint\":\"https://fixturestore.blob.core.windows.net/\"}" >"$destination" ;;
        "Checking the document container") printf "%s\n" "{\"name\":\"documents\",\"publicAccess\":\"None\"}" >"$destination" ;;
        "Checking Foundry account")
          printf "%s\n" "{\"id\":\"/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/rg-fixture/providers/Microsoft.CognitiveServices/accounts/fixture-ai\",\"endpoint\":\"https://fixture-ai.openai.azure.com/\",\"publicAccess\":\"Disabled\"}" >"$destination" ;;
        "Checking Foundry model deployments")
          printf "%s\n" "[{\"name\":\"ethel-inference\",\"state\":\"Succeeded\"}]" >"$destination" ;;
        "Checking the selected Key Vault")
          printf "%s\n" "\"/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/rg-fixture/providers/Microsoft.KeyVault/vaults/fixturevault\"" >"$destination" ;;
        "Checking Key Vault metadata")
          printf "%s\n" "[{\"name\":\"ai-provider-api-key\",\"enabled\":true},{\"name\":\"postgres-admin-password\",\"enabled\":true},{\"name\":\"ethelapp-admin-password\",\"enabled\":true}]" >"$destination" ;;
        "Creating a private temporary AKS context"|"Configuring temporary AKS authentication")
          : >"$destination" ;;
        "Checking Kubernetes API access")
          printf "%s\n" "{\"items\":[{\"status\":{\"conditions\":[{\"type\":\"Ready\",\"status\":\"True\"}]}}]}" >"$destination" ;;
        "Checking managed Gateway API class")
          printf "%s\n" "{\"status\":{\"conditions\":[{\"type\":\"Accepted\",\"status\":\"True\"}]}}" >"$destination" ;;
        "Checking managed HTTPS CRDs")
          status=True
          [[ "$*" != *" get crd defaultdomaincertificates."* ]] || status=False
          printf "{\"status\":{\"conditions\":[{\"type\":\"Established\",\"status\":\"%s\"}]}}\n" "$status" >"$destination" ;;
        "Checking the managed public domain") printf "%s\n" "0123456789abcdef01234567.swedencentral.aksapp.io" >"$destination" ;;
        *) printf "Unexpected preflight step: %s\n" "$label" >&2; return 1 ;;
      esac
    }
    if deploy_check_target; then
      printf "Expected preflight blockers were not reported.\n" >&2
      exit 1
    fi
    printf "%s\n" "${deploy_blockers[@]}"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *'Blob Storage must use HTTPS and managed identity, with shared-key access disabled.'* ]]
  [[ "$output" == *'A configured Foundry model deployment is missing or not successful.'* ]]
  [[ "$output" == *'defaultdomaincertificates.approuting.kubernetes.azure.com is not Established.'* ]]
  [ "$(printf '%s\n' "$output" | wc -l)" -eq 3 ]
}

@test "image builds use only verified exports and accept only matching ACR run digests" {
  run bash -c '
    set -euo pipefail
    source "$TEST_ROOT/scripts/deploy-images.sh"
    die() { printf "%s\n" "$2" >&2; exit "$1"; }
    work=$BATS_TEST_TMPDIR
    declare -A env_values=(
      [ACR_NAME]=fixtureacr [ACR_LOGIN_SERVER]=fixtureacr.azurecr.io
      [AZURE_RESOURCE_GROUP]=rg-fixture [AZURE_SUBSCRIPTION_ID]=fixture-subscription
    )
    for spec in 0:backend/Dockerfile 1:ethelflow.Dockerfile; do
      repo=$work/source-${spec%%:*}
      file=$repo/${spec#*:}
      mkdir -p "$(dirname "$file")"
      git -C "$repo" init -q
      printf "FROM scratch\n" >"$file"
      git -C "$repo" add .
      git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm fixture
      printf "dirty\n" >"$file"
      touch "$repo/untracked"
    done
    app=$(git -C "$work/source-0" rev-parse HEAD)
    flow=$(git -C "$work/source-1" rev-parse HEAD)
    deploy_run() {
      local destination=$3
      shift 3
      if [[ "$1" != az ]]; then "$@" >"$destination"; return; fi
      local context=${@: -1} image repository commit file
      case "$context" in
        */build-ethelapp)
          repository=ethelapp; file=backend/Dockerfile; commit=$app
          [[ " $* " == *" --build-arg VCS_REF=$app "* ]] || exit 8 ;;
        */build-ethelflow)
          repository=ethelflow; file=ethelflow.Dockerfile; commit=$flow
          [[ " $* " == *" --target runtime "* && " $* " == *" --build-arg SOURCE_REVISION=$flow "* &&
            " $* " == *" --build-arg ETHELFLOW_INSTALL_AZURE_BLOB=1 "* ]] || exit 8 ;;
        *) exit 8 ;;
      esac
      [[ $(<"$context/$file") == "FROM scratch" && ! -e "$context/untracked" &&
        -f "$context/$file" && " $* " == *" --file $context/$file --platform linux/amd64 "* &&
        " $* " == *" --image $repository:$commit-{{.Run.ID}} "* ]] || exit 8
      image=$commit-ca1
      if [[ "$repository" == ethelflow ]]; then image=wrong-tag; fi
      jq -n --arg repo "$repository" --arg tag "$image" '"'"'
        {status:"Succeeded",runId:"ca1",outputImages:[{
          registry:"fixtureacr.azurecr.io",repository:$repo,tag:$tag,digest:("sha256:"+("a"*64))
        }]}
      '"'"' >"$destination"
    }
    deploy_build_images "$app" "$flow"
  '
  [ "$status" -eq 1 ]
  [[ "$output" == *'ACR did not return a successful ethelflow build with one matching image digest.'* ]]
  jq -e '.runId == "ca1" and .image == ("fixtureacr.azurecr.io/ethelapp@sha256:" + ("a"*64))' \
    "$BATS_TEST_TMPDIR/image-ethelapp.json"
  [ ! -s "$BATS_TEST_TMPDIR/image-ethelflow.json" ]
}

@test "private workload manifests isolate App and Flow and use one digest for all Flow processes" {
  local digest=sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
  run jq -n --arg app_image "fixtureacr.azurecr.io/ethelapp@$digest" \
    --arg flow_image "fixtureacr.azurecr.io/ethelflow@$digest" \
    --arg blob_endpoint 'https://fixture.blob.core.windows.net/' --arg document_container documents \
    --arg runtime_client fixture --arg tenant fixture --arg vault fixture -f "$TEST_ROOT/scripts/filters/workloads.jq"
  [ "$status" -eq 0 ]
  jq -e --arg flow "fixtureacr.azurecr.io/ethelflow@$digest" '
    [.items[] | select(.kind == "Deployment")] as $deployments |
    [.items[] | select(.kind == "Service")] as $services |
    ($deployments | length) == 14 and
    ([$deployments[] | select(.spec.template.spec.containers[0].image == $flow)] | length) == 13 and
    ([$deployments[] | select(any(.spec.template.spec.volumes[]; .name == "ethelflow-ai-provider")) |
      .metadata.name] | sort) == ["embedding", "ethelflow", "provider-files", "reasoning"] and
    ($services | length) == 13 and
    all($services[]; .spec.type == "ClusterIP" and .metadata.name != "derivation-worker") and
    all($deployments[]; .spec.template.spec.nodeSelector == {"azethel.org/workload": "application"} and
      (.spec.template.spec | has("tolerations") | not)) and
    any($deployments[]; .metadata.name == "derivation-worker" and
      .spec.template.spec.containers[0].readinessProbe.exec.command[-1] == "--check-ready") and
    any(.items[]; .kind == "ConfigMap" and .data.ETHELFLOW_BLOB_API_VERSION == "2025-11-05") and
    any(.items[]; .kind == "NetworkPolicy" and .spec.podSelector == {} and .spec.ingress == []) and
    all(.items[]; .kind != "Secret" and .kind != "Gateway" and .kind != "HTTPRoute")
  ' <<<"$output"
}

@test "application node pool renders untainted for single-node colocation with the configured minimal SKU" {
  run env PATH="${PATH#"$TOOLS:"}" kubectl kustomize "$REPO_ROOT/k8s/base"
  [ "$status" -eq 0 ]
  [[ "$output" == *'name: ethel-application'* && "$output" == *'replicas: 1'* &&
     "$output" == *'azethel.org/workload: application'* && "$output" == *'- Standard_D2as_v6'* &&
     "$output" != *'taints:'* ]]
}

@test "managed HTTPS render accepts the assigned domain and exposes only the App HTTPS listener" {
  local host=ethel.0123456789abcdef01234567.swedencentral.aksapp.io
  run bash -c '
    set -euo pipefail
    root=$TEST_ROOT work=$BATS_TEST_TMPDIR
    source "$root/scripts/deploy-workloads.sh"
    die() { printf "%s\n" "$2" >&2; exit "$1"; }
    printf "%s\n" "$1" >"$work/deploy-domain"
    deploy_render_https
    cat "$work/managed-https.yaml"
  ' bash "${host#ethel.}"
  [ "$status" -eq 0 ]
  [[ "$output" == *'kind: DefaultDomainCertificate'* && "$output" == *'gatewayClassName: approuting-istio'* ]]
  [[ "$output" == *"hostname: \"$host\""* && "$output" == *"- \"$host\""* ]]
  [[ "$output" == *'protocol: HTTPS'* && "$output" == *'port: 443'* ]]
  [[ "$output" != *'name: ethelflow'* && "$output" != *'port: 80'$'\n'* ]]
  [[ "$output" == *'name: Link'*'title="EthelApp"'*'title="EthelFlow"'* ]]
  [ "$(grep -c 'kind: HTTPRoute' <<<"$output")" -eq 1 ]
  gateway_policy=$(awk '/^  name: ethelapp-gateway-https$/ {capture=1} capture {print} capture && /^---$/ {exit}' <<<"$output")
  [ "$gateway_policy" = "$(printf '%s\n' \
    '  name: ethelapp-gateway-https' \
    '  namespace: ethel' \
    'spec:' \
    '  podSelector:' \
    '    matchLabels:' \
    '      gateway.networking.k8s.io/gateway-name: ethelapp' \
    '      gateway.networking.k8s.io/gateway-class-name: approuting-istio' \
    '  policyTypes: [Ingress]' \
    '  ingress:' \
    '    - ports:' \
    '        - port: 443' \
    '          protocol: TCP' \
    '---')" ]

  run bash -c '
    set -euo pipefail
    root=$TEST_ROOT work=$BATS_TEST_TMPDIR
    source "$root/scripts/deploy-workloads.sh"
    die() { printf "%s\n" "$2" >&2; exit "$1"; }
    printf "%s\n" "wrong.example.org" >"$work/deploy-domain"
    deploy_render_https
  '
  [ "$status" -eq 1 ]
  [[ "$output" == *'verified managed AKS domain'* ]]
}

@test "deploy rejects unsupported provisioning flags and JSON output before tool access" {
  run "$CLI" deploy --deployed
  [ "$status" -eq 2 ]
  [[ "$output" == *'--deployed is not supported'* ]]
  run "$CLI" deploy --output json
  [ "$status" -eq 2 ]
  [[ "$output" == *'supports text output only'* ]]
  [ ! -e "$TOOL_LOG" ]
}

@test "credential setup Jobs are bounded and use the owning migration images" {
  run jq -n --arg app_image app --arg flow_image flow --arg client client --arg tenant tenant \
    --arg vault vault --arg postgres postgres --arg admin_secret selected-admin --arg principal principal \
    --arg endpoint endpoint --arg embedding embedding --arg inference inference \
    --rawfile bootstrap "$TEST_ROOT/scripts/bootstrap-databases.py" --rawfile smoke "$TEST_ROOT/scripts/smoke-workload.py" \
    --rawfile verify "$TEST_ROOT/scripts/verify-schema.py" \
    -f "$TEST_ROOT/scripts/filters/setup-jobs.jq"
  [ "$status" -eq 0 ]
  jq -e '
    all(.[] | select(.kind == "Job"); .spec.backoffLimit == 0 and .spec.activeDeadlineSeconds == 600) and
    all(.[] | select(.kind == "Job" and .metadata.name != "ethel-dependency-smoke");
      .spec.template.spec.serviceAccountName == "ethel-bootstrap") and
    .dependencies.spec.template.spec.serviceAccountName == "ethel-runtime" and
    .app_migration.spec.template.spec.containers[0].image == "app" and
    .flow_migration.spec.template.spec.containers[0].image == "flow" and
    all(.app_migration, .flow_migration;
      .spec.template.spec.containers[0].command[-1] | contains("verify-schema.py")) and
    (.app_admin.spec.template.spec.containers[0].command | index("--reset-password")) == null and
    ([.support.items[] | select(.kind == "SecretProviderClass" and
      (.spec.parameters.objects | contains("selected-admin"))) | .metadata.name] == ["ethelapp-admin"])
  ' <<<"$output"
}

mock_rollout() {
  bash -c '
    set -euo pipefail
    root=$TEST_ROOT work=$BATS_TEST_TMPDIR
    source "$root/scripts/deploy-release.sh"
    die() { printf "%s\n" "$2" >&2; exit "$1"; }
    printf "%s\n" "0123456789abcdef01234567.swedencentral.aksapp.io" >"$work/deploy-domain"
    deploy_run() { printf "%s\n" "$1"; }
    deploy_apply() { printf "%s\n" "$1"; }
    deploy_prepare_admin() { printf "%s\n" "prepare admin"; }
    deploy_build_images() {
      printf "%s\n" "build"
      printf "%s\n" "{\"commit\":\"app\",\"image\":\"fixture/app\",\"runId\":\"a\"}" >"$work/image-ethelapp.json"
      printf "%s\n" "{\"commit\":\"flow\",\"image\":\"fixture/flow\",\"runId\":\"b\"}" >"$work/image-ethelflow.json"
    }
    deploy_render_private() { :; }
    deploy_render_setup() { printf "%s\n" "{\"support\":{}}" >"$work/setup-jobs.json"; }
    deploy_render_https() { :; }
    deploy_wait_nodes() { :; }
    deploy_job() {
      printf "%s\n" "$1"
      [[ "$1" != "$fail_stage" ]] || die 1 "migration failed"
    }
    deploy_wave() { printf "rollout %s\n" "$1"; }
    deploy_verify_https() { printf "verify HTTPS %s\n" "$1"; }
    deploy_kube() {
      printf "%s\n" "$1"
      if [[ "$1" == "Verifying release lock ownership" ]]; then
        jq -n --arg owner "$(basename "$work")" \
          '\''{data:{owner:$owner},metadata:{uid:"lock-uid",resourceVersion:"2"}}'\'' >"$3"
      fi
    }
    fail_stage=$1
    deploy_release app flow
  ' bash "$1"
}

@test "a rollout failure cannot publish HTTPS or clear the release lock" {
  run mock_rollout flow_migration
  [ "$status" -eq 1 ]
  [[ "$output" == *'Acquiring the ethel release lock'*'build'*'databases'*'flow_migration'*'migration failed'* ]]
  [[ "$output" != *'Applying managed HTTPS resources'* && "$output" != *'Releasing the workload lock'* ]]
}

@test "a successful rollout publishes HTTPS after dependencies and releases only its own lock" {
  run mock_rollout ''
  [ "$status" -eq 0 ]
  [[ "$output" == *'app_admin'*'dependencies'*'rollout agents'*'rollout derivation-worker'*'rollout ethelflow'*'rollout ethelapp'* ]]
  [[ "$output" == *'Applying managed HTTPS resources'*'verify HTTPS '*\
'Recording the verified workload release'*'Releasing the workload lock'*'App is ready over HTTPS:'* ]]
  jq -e '.preconditions == {uid:"lock-uid",resourceVersion:"2"}' "$BATS_TEST_TMPDIR/unlock.json"
}

@test "saved deployment outputs cannot be overridden by process environment" {
  run bash -c '
    set -euo pipefail
    root="$TEST_ROOT"
    source "$root/scripts/runtime.sh"
    source "$root/scripts/settings.sh"
    runtime_init
    declare -A overrides=()
    export AKS_CLUSTER_NAME=attacker-cluster
    settings_load
    [[ "${env_values[AKS_CLUSTER_NAME]}" == aks-fixture ]]
  '
  [ "$status" -eq 0 ]
}
