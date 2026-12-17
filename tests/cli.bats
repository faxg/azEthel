#!/usr/bin/env bats
load test_helper
setup() { setup_cli; }

@test "help, version, completion and validation do not need a worker or report tools" {
  run "$CLI"
  [ "$status" -eq 0 ]
  [[ "$output" == azEthel\ 0.9.0* ]]
  [[ "$output" == *'menu, ui'* ]]
  [[ "$output" == *'Diagnose never looks up prices'* ]]
  run "$CLI" version --output json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.version == "0.9.0" and .ux == "gum" and (has("go") | not)'
  run "$CLI" --version
  [ "$status" -eq 0 ]
  [[ "$output" == azEthel\ 0.9.0$'\n'* ]]
  run "$CLI" validate --purge
  [ "$status" -eq 2 ]
  [[ "$output" == *'--purge is not supported'* ]]
  for shell in bash zsh fish powershell; do
    run "$CLI" completion "$shell"
    [ "$status" -eq 0 ]
    [[ "$output" == *diagnose* && "$output" == *ui* && "$output" == *create-or-use* && "$output" == *--verbose* && "$output" == *--skip-foundry-user-role* && "$output" == *--remove-foundry-user-role* && "$output" != *--recover-key-vault* ]]
    [ "$(grep -o -- '--location\b' <<<"$output" | wc -l)" -eq 1 ]
  done
  for args in 'diagnoes' 'diagnose --output=yaml' 'refs --location=x' 'diagnose --location' 'diagnose --check' 'diagnose --check-refs=maybe' 'diagnose --yes' 'estimate --skip-postgres' 'create-or-use' 'create-or-use rg-one rg-two' 'provision --output=json' 'provision --check-azure' 'provision --skip-foundry-user-role --remove-foundry-user-role' 'validate --yes' 'validate --output=json' 'deprovision --location=x' 'diagnose --deployed' 'menu' 'ui'; do
    read -r -a words <<<"$args"
    run "$CLI" "${words[@]}"
    [ "$status" -eq 2 ]
    [[ "$output" == *Error:* ]]
  done
}

@test "provision help describes deployment lifetime naming without resource-specific recovery" {
  run "$CLI" provision --help
  [ "$status" -eq 0 ]
  [[ "$output" == *'rg-<prefix>-<unique>'* && "$output" == *'existing targets unchanged'* ]]
  [[ "$output" == *'--fix-key-vault-access=false'*'Disable automatic Key Vault RBAC repair'* ]]
  [[ "$output" == *'--skip-foundry-user-role'*'Foundry User'* ]]
  [[ "$output" == *'--remove-foundry-user-role'*'Foundry User'* ]]
  [[ "$output" == *'--ai-location REGION'* ]]
  run "$CLI" provision --recover-key-vault
  [ "$status" -eq 2 ]
  [[ "$output" == *'Unknown option'* ]]
  run "$CLI" validate --skip-foundry-user-role
  [ "$status" -eq 2 ]
  [[ "$output" == *'--skip-foundry-user-role is not supported'* ]]
  run "$CLI" validate --remove-foundry-user-role
  [ "$status" -eq 2 ]
  [[ "$output" == *'--remove-foundry-user-role is not supported'* ]]
  [ ! -e "$TOOL_LOG" ]
}

@test "AI region overrides are available to diagnose, provision and validate" {
  run "$CLI" diagnose --help
  [ "$status" -eq 0 ]
  [ "$(grep -c -- '--ai-location' <<<"$output")" -eq 1 ]
  for command in provision validate; do
    run "$CLI" "$command" --help
    [ "$status" -eq 0 ]
    [ "$(grep -c -- '--ai-location' <<<"$output")" -eq 1 ]
    run "$CLI" "$command" --ai-location=westeurope --help
    [ "$status" -eq 0 ]
  done
  run "$CLI" estimate --help
  [ "$status" -eq 0 ]
  [[ "$output" != *--ai-location* ]]
  for shell in bash zsh fish powershell; do
    run "$CLI" completion "$shell"
    [ "$status" -eq 0 ]
    [[ "$output" == *--ai-location* && "$output" == *--check-refs* && "$output" == *--check-azure* ]]
  done
  run "$CLI" diagnose --check
  [ "$status" -eq 2 ]
  [[ "$output" == *'--check is not supported'* ]]
  [ ! -e "$TOOL_LOG" ]
}

@test "raw passthrough preserves arguments, environment, cwd, streams and exit" {
  cat >"$TOOLS/az" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$PWD" "$SENTINEL" "$@"
cat
printf 'native stderr\n' >&2
exit 7
STUB
  export SENTINEL=preserved
  run bash -c 'cd "$TEST_ROOT"; printf "stdin\n" | "$CLI" az query "a value" >"$TEST_ROOT/out" 2>"$TEST_ROOT/err"'
  [ "$status" -eq 7 ]
  [ "$(cat "$TEST_ROOT/out")" = "$(printf '%s\n' "$TEST_ROOT" preserved query 'a value' stdin)" ]
  [ "$(cat "$TEST_ROOT/err")" = 'native stderr' ]
}

@test "JSON reports retain their shape while interactive stderr links to the portal" {
  run env TERM=xterm-256color script -qec \
    '"$CLI" diagnose --output json >"$TEST_ROOT/report.json"; jq -e ".command == \"diagnose\"" "$TEST_ROOT/report.json" >/dev/null' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" != *'Azure portal'* ]]
  run env TERM=xterm-256color script -qec \
    '"$CLI" diagnose --verbose --output json >"$TEST_ROOT/report.json"; jq -e ".command == \"diagnose\"" "$TEST_ROOT/report.json" >/dev/null' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\033]8;;https://portal.azure.com/#browse/resourcegroups\033\\Azure portal'* ]]
}

@test "raw signal termination and missing tools are explicit" {
  printf '#!/usr/bin/env bash\nkill -TERM $$\n' >"$TOOLS/az"
  run "$CLI" az
  [ "$status" -eq 143 ]
  mkdir "$BATS_TEST_TMPDIR/empty"
  run /bin/bash "$CLI" azd --help
  [ "$status" -ne 0 ]
  run -127 env PATH="$BATS_TEST_TMPDIR/empty" /bin/bash "$CLI" azd secret-value
  [ "$status" -eq 127 ]
  [[ "$output" != *secret-value* ]]
}

@test "settings honor explicit empty options and selected azd targets without evaluation" {
  export AZD_VALUES=$'AZURE_LOCATION="northeurope"\nAZURE_SUBSCRIPTION_ID="selected-target"\nUNRELATED="private"'
  AZD_VALUES+=$(printf '\nPOSTGRES_SKU_NAME="$(touch %s/evaluated)"' "$TEST_ROOT")
  export AZURE_LOCATION=westeurope
  run "$CLI" diagnose --location= --output json
  [ "$status" -eq 1 ]
  printf '%s' "$output" | jq -e '.settings[] | select(.name == "AZURE_LOCATION") | .value == "" and .source == "option"'
  [[ "$output" != *selected-target* && "$output" != *private* ]]
  [ ! -e "$TEST_ROOT/evaluated" ]
  [ "$(grep -c 'env get-values --environment fixture --no-prompt$' "$TOOL_LOG")" -eq 1 ]
}

@test "an invalid azd snapshot does not apply its partial settings or target" {
  export AZD_VALUES=$'AZURE_LOCATION="northeurope"\nAZURE_SUBSCRIPTION_ID="partial-target"\nAZURE_AI_LOCATION="unterminated'
  run bash -c '
    set -euo pipefail
    source "$TEST_ROOT/scripts/runtime.sh"
    source "$TEST_ROOT/scripts/settings.sh"
    root="$TEST_ROOT"
    runtime_init
    declare -A overrides=()
    settings_load
    [[ -n "$SETTINGS_ERROR" && ! ${env_values[AZURE_SUBSCRIPTION_ID]+present} ]]
    [[ "${settings[AZURE_LOCATION]}" == swedencentral ]]
  '
  [ "$status" -eq 0 ]
}

@test "bounded execution redacts stderr and handles a timeout" {
  run bash -c '
    set -euo pipefail
    source "$TEST_ROOT/scripts/runtime.sh"
    runtime_init
    if run_capture "$work/out" 0.05 bash -c "printf private >&2; exec sleep 5"; then exit 9; fi
    printf "%s" "$RUN_ERROR"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *'time limit'* && "$output" != *private* ]]
}

@test "managed text commands report total minutes and seconds without changing exit status" {
  local exit_code
  for exit_code in 0 7 130; do
    run env EXPECTED_STATUS="$exit_code" bash -c '
      set -euo pipefail
      source "$TEST_ROOT/scripts/runtime.sh"
      output=text
      runtime_init
      SECONDS=$((runtime_started_at + 3723))
      exit "$EXPECTED_STATUS"
    '
    [ "$status" -eq "$exit_code" ]
    [[ "$output" == 'Total time: 62:03' ]]
  done
}

@test "managed JSON commands omit elapsed-time text on both streams" {
  run bash -c '
    set -euo pipefail
    source "$TEST_ROOT/scripts/runtime.sh"
    output=json
    runtime_init
    SECONDS=$((runtime_started_at + 125))
    printf "{}\n"
  '
  [ "$status" -eq 0 ]
  [ "$output" = '{}' ]
}

@test "change records distinguish local settings and Azure repairs without storing secret arguments" {
  run bash -c '
    set -euo pipefail
    root="$TEST_ROOT"
    source "$root/scripts/runtime.sh"
    verbose=true
    declare -A env_values=([AZURE_SUBSCRIPTION_ID]=fixture-subscription [AZURE_RESOURCE_GROUP]=rg-fixture)
    runtime_init
    changes_begin azd env set POSTGRES_ADMIN_PASSWORD SENSITIVE-DO-NOT-RECORD
    changes_end 0
    changes_begin az provider register --namespace Microsoft.KeyVault
    changes_end 0
    jq -es '\''length == 4 and .[1].scope == "local" and .[3].scope == "azure" and
      .[3].state == "succeeded" and (.[3].action | contains("Microsoft.KeyVault"))'\'' "$changes_file"
    [[ "$(stat -c %a "$changes_file")" == 600 ]]
    ! grep -q SENSITIVE "$changes_file"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *'What changed'* && "$output" == *POSTGRES_ADMIN_PASSWORD* && "$output" != *SENSITIVE* ]]
}

@test "interrupted managed changes retain an uncertain persistent result" {
  run bash -c '
    set -euo pipefail
    root="$TEST_ROOT"
    source "$root/scripts/runtime.sh"
    declare -A env_values=()
    runtime_init
    changes_begin az group delete --name rg-fixture
    exit 130
  '
  [ "$status" -eq 130 ]
  [[ "$output" == *'may have left partial changes'* && "$output" == *'Change record:'* && "$output" != *'What changed'* ]]
  jq -es 'length == 2 and .[0].state == "attempted" and .[1].state == "uncertain"' "$TEST_ROOT"/.azure/changes/*.jsonl
}

@test "what-if records only resource predictions and never full response properties" {
  run bash -c '
    set -euo pipefail
    root="$TEST_ROOT"
    source "$root/scripts/runtime.sh"
    verbose=true
    declare -A env_values=()
    runtime_init
    printf '\''{"changes":[{"resourceId":"/subscriptions/fixture/resourceGroups/rg/providers/example/item","changeType":"Create","after":{"password":"SENSITIVE"}}]}'\'' >"$work/preview.json"
    changes_predictions "$work/preview.json" az deployment group what-if
    jq -es '\''length == 1 and .[0].state == "planned"'\'' "$changes_file"
    ! grep -q SENSITIVE "$changes_file"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *'planned:'* && "$output" != *SENSITIVE* ]]
}

@test "repository defaults load from shared configuration without changing override precedence" {
  jq '.data.DEFAULT_AKS_KUBERNETES_VERSION="1.37" | .data.DEFAULT_POSTGRES_VERSION="17"' \
    "$TEST_ROOT/config/settings.json" >"$TEST_ROOT/config/settings.next"
  mv "$TEST_ROOT/config/settings.next" "$TEST_ROOT/config/settings.json"
  export AZD_VALUES=$'AZURE_LOCATION="northeurope"\nPOSTGRES_VERSION="18"'
  run bash -c '
    set -euo pipefail
    root="$TEST_ROOT"
    source "$root/scripts/runtime.sh"
    source "$root/scripts/settings.sh"
    runtime_init
    declare -A overrides=([POSTGRES_VERSION]=19)
    settings_load
    [[ "${settings[AKS_KUBERNETES_VERSION]}" == 1.37 && "${setting_sources[AKS_KUBERNETES_VERSION]}" == default ]]
    [[ "${setting_defaults[AZURE_LOCATION]}" == swedencentral && "${settings[AZURE_AI_LOCATION]}" == swedencentral ]]
    [[ "${setting_sources[AZURE_AI_LOCATION]}" == default ]]
    [[ "${settings[AZURE_LOCATION]}" == northeurope && "${setting_sources[AZURE_LOCATION]}" == environment ]]
    [[ "${settings[POSTGRES_VERSION]}" == 19 && "${setting_sources[POSTGRES_VERSION]}" == option ]]
    [[ "${setting_defaults[POSTGRES_VERSION]}" == 17 ]]
  '
  [ "$status" -eq 0 ]
}

@test "invalid shared configuration fails explicitly before reading the selected environment" {
  local invalid
  for invalid in 'del(.data.DEFAULT_POSTGRES_VERSION)' '.data.APP_NODE_VCPUS="not-a-number"' \
    'del(.data.KEY_VAULT_ENABLE_PURGE_PROTECTION)' '.data.KEY_VAULT_ENABLE_PURGE_PROTECTION="yes"'; do
    jq "$invalid" "$REPO_ROOT/config/settings.json" >"$TEST_ROOT/config/settings.json"
    run "$CLI" estimate --output json
    [ "$status" -eq 1 ]
    [[ "$output" == *'Cannot load config/settings.json'* ]]
    [ ! -s "$TOOL_LOG" ]
  done
}

@test "headless cancellation terminates children without publishing a partial report" {
  mkdir "$BATS_TEST_TMPDIR/runtime"
  export TMPDIR="$BATS_TEST_TMPDIR/runtime" TOOL_DELAY=5 CANCEL_PIDFILE="$BATS_TEST_TMPDIR/child.pid"
  run timeout 4 bash -c '
    "$CLI" diagnose --output json >"$TEST_ROOT/out" 2>"$TEST_ROOT/err" &
    pid=$!
    for (( i=0; i<200; i++ )); do
      [[ ! -s "$CANCEL_PIDFILE" ]] || break
      sleep 0.01
    done
    kill -TERM "$pid"
    wait "$pid"
  '
  [ "$status" -eq 143 ]
  [ -s "$CANCEL_PIDFILE" ]
  child=$(cat "$CANCEL_PIDFILE")
  ! kill -0 "$child" 2>/dev/null
  [ ! -s "$TEST_ROOT/out" ]
  [ -z "$(find "$TMPDIR" -mindepth 1 -print -quit)" ]
}

@test "post-create setup stops when shell acceptance fails" {
  mkdir "$TEST_ROOT/.devcontainer" "$TEST_ROOT/tests"
  cp "$REPO_ROOT/.devcontainer/setup.sh" "$TEST_ROOT/.devcontainer/"
  printf '#!/usr/bin/env bash\nexit 42\n' >"$TEST_ROOT/tests/run.sh"
  printf '#!/usr/bin/env bash\ntouch "$TEST_ROOT/smoke-ran"\n' >"$CLI"
  run /bin/bash "$TEST_ROOT/.devcontainer/setup.sh"
  [ "$status" -eq 42 ]
  [ ! -e "$TEST_ROOT/smoke-ran" ]
}
