#!/usr/bin/env bats
load test_helper

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export REPO_ROOT
}

@test "Portal template keeps secrets secure and makes application outputs depend on rollout" {
  run jq -e '
    .parameters.postgresAdminPassword.type == "securestring" and
    (.parameters.postgresAdminPassword | has("defaultValue") | not) and
    (.parameters.deploymentConsent | has("defaultValue") | not) and
    .parameters.deploymentConsent.allowedValues == ["I agree"] and
    ([.outputs.APP_URL, .outputs.ADMIN_USERNAME, .outputs.ADMIN_PASSWORD_URL] |
      all(.value | contains("azethel-portal-rollout"))) and
    ([.. | objects | select(.type? == "Microsoft.Resources/deploymentScripts")] |
      length == 2 and all(.properties.cleanupPreference == "OnSuccess")) and
    ([.. | objects | select(.type? == "Microsoft.Authorization/roleAssignments")] |
      all(.properties.roleDefinitionId | contains("8e3af657-a8ff-443c-a75c-2fe8c4bcb635") | not))
  ' "$REPO_ROOT/infra/portal/azuredeploy.json"
  [ "$status" -eq 0 ]
}

@test "Portal asks for the target and credential before consent, without internal settings" {
  run jq -e '(.parameters | keys_unsorted) == [
    "environmentName", "applicationRegion", "aiRegion", "postgresAdminPassword",
    "rolloutId", "deploymentConsent"
  ]' "$REPO_ROOT/infra/portal/azuredeploy.json"
  [ "$status" -eq 0 ]
}

@test "Portal registration role uses only provider and feature registration actions" {
  run jq -e '
    [.. | objects |
      select(.type? == "Microsoft.Authorization/roleDefinitions" and
        .properties.description? == "Register Azure resource providers and AKS preview features for the azEthel Portal deployment.")] as $roles |
    ($roles | length) == 1 and
    $roles[0].properties.permissions[0].actions == [
      "Microsoft.Resources/subscriptions/read",
      "Microsoft.Resources/subscriptions/providers/read",
      "Microsoft.Features/providers/features/read",
      "Microsoft.Resources/subscriptions/providers/register/action",
      "Microsoft.Features/providers/features/register/action"
    ] and
    ([$roles[0].properties.permissions[0].actions[] | select(contains("*"))] | length == 0)
  ' "$REPO_ROOT/infra/portal/azuredeploy.json"
  [ "$status" -eq 0 ]
}

@test "Portal displays the GitLab pins from the exact azEthel revision used for rollout" {
  local revision manifest template="$REPO_ROOT/infra/portal/azuredeploy.json"
  revision=$(jq -er '.variables.sourceRevision | select(test("^[a-f0-9]{40}$"))' "$template")
  manifest=$(git -C "$REPO_ROOT" show "$revision:config/sources.json")
  run jq -e --argjson manifest "$manifest" '
    .metadata.workloadSources == ($manifest | map({name, url, ref, commit})) and
    (.parameters.deploymentConsent.metadata.description as $consent |
      all($manifest[]; (.ref | ltrimstr("refs/tags/")) as $tag | $consent | contains($tag))) and
    ([.resources[] | select(.name == "azethel-portal-rollout") |
      .properties.environmentVariables[] | select(.name == "SOURCE_REVISION") | .value] ==
      ["[variables('\''sourceRevision'\'')]"])
  ' "$template"
  [ "$status" -eq 0 ]
}

@test "Portal grants administrator access to the deployer without an editable object ID" {
  run jq -e '
    (.parameters | has("administratorObjectId") | not) and
    .variables.administratorObjectId == "[deployer().objectId]" and
    ([.resources[] | select(.name == "portal-foundation") | .properties.parameters.clusterAdminPrincipalId.value] ==
      ["[variables('\''administratorObjectId'\'')]"]) and
    ([.resources[] | select(.name == "portal-foundation") | .properties.parameters.enableManagedHttps.value] ==
      [true]) and
    ([.resources[] | select(.name == "portal-foundation") | .properties.parameters.grantFoundryUserRole.value] ==
      [true]) and
    ([.resources[] | select(.name == "portal-workload-access") | .properties.parameters.administratorObjectId.value] ==
      ["[variables('\''administratorObjectId'\'')]"])
  ' "$REPO_ROOT/infra/portal/azuredeploy.json"
  [ "$status" -eq 0 ]
}

@test "Portal generation embeds current runners and enforces the shared region policy" {
  run jq -e --rawfile prerequisite "$REPO_ROOT/scripts/portal-prerequisites.sh" \
    --rawfile rollout "$REPO_ROOT/scripts/portal-deploy.sh" \
    --slurpfile settings "$REPO_ROOT/config/settings.json" \
    --rawfile regions "$REPO_ROOT/config/eu-data-boundary-regions.txt" '
      ($regions | split("\n") | map(gsub("\r$"; "")) |
        map(select(length > 0 and (startswith("#") | not)))) as $regions |
      .parameters.applicationRegion.allowedValues == $regions and
      .parameters.aiRegion.allowedValues == $regions and
      .parameters.applicationRegion.defaultValue == $settings[0].data.DEFAULT_AZURE_LOCATION and
      .parameters.aiRegion.defaultValue == $settings[0].data.DEFAULT_AZURE_AI_LOCATION and
      (.variables | [.[] | select(. == $prerequisite or . == $rollout)] |
        sort == ([$prerequisite, $rollout] | sort)) and
      ([.parameters[].defaultValue? | strings] | all(startswith("[variables(") | not))
    ' "$REPO_ROOT/infra/portal/azuredeploy.json"
  [ "$status" -eq 0 ]
}

@test "Portal prerequisites require consent and a valid environment before invoking Azure" {
  run env -u DEPLOYMENT_CONSENT bash "$REPO_ROOT/scripts/portal-prerequisites.sh"
  [ "$status" -eq 2 ]
  [[ "$output" == *'Explicit consent'* ]]
  run env DEPLOYMENT_CONSENT='I agree' ENVIRONMENT_NAME='invalid name' bash "$REPO_ROOT/scripts/portal-prerequisites.sh"
  [ "$status" -eq 2 ]
  [[ "$output" == *'Environment name'* ]]
}

@test "Portal waits for RBAC and registers missing providers before refreshing AKS" {
  run bash -c '
    set -euo pipefail
    export DEPLOYMENT_CONSENT="I agree" ENVIRONMENT_NAME=fixture SUBSCRIPTION_ID=subscription
    export LOG="$BATS_TEST_TMPDIR/actions"
    az() {
      printf "%s\n" "$*" >>"$LOG"
      if [[ "$*" == "provider show --namespace Microsoft.ContainerService "* && "$*" == *"--query namespace "* && ! -e "$LOG.ready" ]]; then
        touch "$LOG.ready"
        printf "AuthorizationFailed\n" >&2
        return 1
      fi
      case "$*" in
        "provider show --namespace Microsoft.Network "*) printf "NotRegistered\n" ;;
        "provider show "*) printf "Registered\n" ;;
        "feature show "*) printf "Registered\n" ;;
      esac
    }
    sleep() { :; }
    export -f az sleep
    bash "$REPO_ROOT/scripts/portal-prerequisites.sh"
    [[ $(grep -c "^provider register " "$LOG") == 2 ]]
    grep -q "^provider register --namespace Microsoft.Network " "$LOG"
    [[ $(tail -n 1 "$LOG") == "provider register --namespace Microsoft.ContainerService "* ]]
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *'Waiting for the subscription registration role'* ]]
  [[ "$output" == *'are registered'* ]]
}

@test "Portal prerequisite errors fail deployment instead of reporting readiness" {
  run bash -c '
    export DEPLOYMENT_CONSENT="I agree" ENVIRONMENT_NAME=fixture SUBSCRIPTION_ID=subscription
    az() {
      case "$*" in
        "provider show "*) printf "Registered\n" ;;
        "feature register "*) printf "AuthorizationFailed\n" >&2; return 1 ;;
      esac
    }
    export -f az
    bash "$REPO_ROOT/scripts/portal-prerequisites.sh"
  '
  [ "$status" -ne 0 ]
  [[ "$output" == *'Portal prerequisite failure'* ]]
  [[ "$output" != *'are registered'* ]]
}

@test "Portal preserves PostgreSQL extensions and relies on declarative managed HTTPS" {
  run bash -c '
    set -euo pipefail
    source "$REPO_ROOT/scripts/portal-deploy.sh"
    RESOURCE_GROUP=group SUBSCRIPTION_ID=subscription postgres=postgres cluster=cluster
    log="$BATS_TEST_TMPDIR/prepare"
    az() {
      printf "%s\n" "$*" >>"$log"
      case "$*" in
        "postgres flexible-server parameter show "*) printf "hstore, VECTOR\n" ;;
      esac
    }
    portal_prepare_workloads
    grep -q -- "--value hstore,uuid-ossp,vector " "$log"
    grep -q "^extension add --name aks-preview " "$log"
    ! grep -Eq "^aks (update|approuting)" "$log"
  '
  [ "$status" -eq 0 ]
}

@test "Portal imports actual foundation outputs into the explicitly selected azd environment" {
  run bash -c '
    set -euo pipefail
    source "$REPO_ROOT/scripts/portal-deploy.sh"
    workspace=$BATS_TEST_TMPDIR checkout=$REPO_ROOT ENVIRONMENT_NAME=fixture
    FOUNDATION_DEPLOYMENT=portal-foundation RESOURCE_GROUP=actual-group
    SUBSCRIPTION_ID=subscription TENANT_ID=tenant
    az() {
      case "$*" in
        "deployment group show "*) printf "%s\n" "{\"KEY_VAULT_NAME\":{\"type\":\"String\",\"value\":\"actual-vault\"},\"AKS_CLUSTER_NAME\":{\"type\":\"String\",\"value\":\"actual-cluster\"},\"POSTGRES_SERVER_NAME\":{\"type\":\"String\",\"value\":\"actual-postgres\"}}" ;;
        "group show "*) printf "swedencentral\n" ;;
        *) return 1 ;;
      esac
    }
    azd() { printf "%s\n" "$*" >>"$workspace/azd-actions"; }
    portal_import_environment
    [[ "$vault" == actual-vault && "$cluster" == actual-cluster && "$postgres" == actual-postgres ]]
    grep -q -- "env set AZURE_RESOURCE_GROUP actual-group --environment fixture --no-prompt" "$workspace/azd-actions"
    grep -q -- "env set POSTGRES_ADMIN_PASSWORD akvs://subscription/actual-vault/postgres-admin-password --environment fixture" "$workspace/azd-actions"
  '
  [ "$status" -eq 0 ]
}

@test "Portal exports only login links after exact HTTP 200 with trusted HTTPS" {
  for http_status in 200 302 503; do
    run env HTTP_STATUS="$http_status" bash -c '
      source "$REPO_ROOT/scripts/portal-deploy.sh"
      workspace=$BATS_TEST_TMPDIR vault=fixturevault AZ_SCRIPTS_OUTPUT_PATH="$BATS_TEST_TMPDIR/output-$HTTP_STATUS.json"
      RESOURCE_GROUP="fixture(group)" TENANT_ID=tenant SUBSCRIPTION_ID=subscription
      kubectl() { printf "%s\n" "{\"data\":{\"url\":\"https://ethel.0123456789abcdef01234567.swedencentral.aksapp.io\"}}"; }
      curl() { printf "%s" "$HTTP_STATUS"; }
      portal_write_outputs
    '
    if [[ "$http_status" == 200 ]]; then
      [ "$status" -eq 0 ]
      jq -e 'keys == ["adminPasswordUrl", "adminUsername", "appUrl"] and
        .appUrl == "https://ethel.0123456789abcdef01234567.swedencentral.aksapp.io" and
        .adminUsername == "ethelapp_admin" and
        (.adminPasswordUrl | test("^https://portal\\.azure\\.com/#@tenant/resource/subscriptions/subscription/resourceGroups/fixture(\\(group\\)|%28group%29)/providers/Microsoft\\.KeyVault/vaults/fixturevault/secrets$"))' \
        "$BATS_TEST_TMPDIR/output-200.json"
    else
      [ "$status" -ne 0 ]
      [ ! -e "$BATS_TEST_TMPDIR/output-$http_status.json" ]
    fi
  done
}

@test "Portal reuses checked CLI release and never publishes outputs after a failed stage" {
  for failure in none check deploy; do
    run env FAILURE="$failure" bash -c '
      source "$REPO_ROOT/scripts/portal-deploy.sh"
      SUBSCRIPTION_ID=subscription TENANT_ID=tenant RESOURCE_GROUP=group ENVIRONMENT_NAME=fixture
      SOURCE_REVISION=0123456789abcdef0123456789abcdef01234567
      RUNNER_CLIENT_ID=identity FOUNDATION_DEPLOYMENT=portal-foundation AZD_VERSION=1.40.1 KUBECTL_VERSION=1.36.7
      export AZ_SCRIPTS_OUTPUT_PATH="$BATS_TEST_TMPDIR/result-$FAILURE"
      export ACTIONS="$BATS_TEST_TMPDIR/actions-$FAILURE"
      tdnf() { :; }
      curl() { :; }
      tar() { printf "#!/bin/sh\nexit 0\n" >"$workspace/bin/azd-linux-amd64"; }
      az() { :; }
      git() {
        case "$*" in
          *"rev-parse HEAD") printf "%s\n" "$SOURCE_REVISION" ;;
          *"checkout --quiet --detach FETCH_HEAD")
            printf "%s\n" "printf \"%s\\\\n\" \"\$*\" >>\"\$ACTIONS\"" \
              "[[ \"\$FAILURE\" != check || \"\$2\" != --check ]] || exit 1" \
              "[[ \"\$FAILURE\" != deploy || \"\$2\" != --yes ]] || exit 1" >"$checkout/azethel" ;;
        esac
      }
      portal_import_environment() { :; }
      portal_prepare_workloads() { :; }
      portal_wait_access() { :; }
      portal_write_outputs() { printf "verified\n" >"$AZ_SCRIPTS_OUTPUT_PATH"; }
      portal_main
    '
    if [[ "$failure" == none ]]; then
      [ "$status" -eq 0 ]
      [ -e "$BATS_TEST_TMPDIR/result-none" ]
      grep -q '^deploy --check ' "$BATS_TEST_TMPDIR/actions-none"
      grep -q '^deploy --yes ' "$BATS_TEST_TMPDIR/actions-none"
    else
      [ "$status" -ne 0 ]
      [ ! -e "$BATS_TEST_TMPDIR/result-$failure" ]
      [[ "$output" == *'Portal rollout failed'* ]]
      if [[ "$failure" == check ]]; then
        ! grep -q -- '--yes' "$BATS_TEST_TMPDIR/actions-check"
      fi
    fi
  done
}
