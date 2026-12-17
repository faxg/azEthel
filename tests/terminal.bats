#!/usr/bin/env bats
load test_helper
setup() {
  setup_cli
  mkdir "$TEST_ROOT/.build"
  cp "$REPO_ROOT/.build/azethel-ui" "$TEST_ROOT/.build/"
}

plain_terminal() {
  printf '%s' "$output" | jq -Rrs '
    gsub("\u001b\\[[0-?]*[ -/]*[@-~]"; "") |
    gsub("\u001b\\][^\u0007\u001b]*(\u0007|\u001b\\\\)"; "") | gsub("\r"; "")'
}

setup_target_menu() {
  export REAL_GUM MENU_CHOICES="$BATS_TEST_TMPDIR/menu-choices" MENU_STATE="$BATS_TEST_TMPDIR/menu-state.json"
  export AZURE_CONFIG_DIR="$BATS_TEST_TMPDIR/azure-cache" AZD_CONFIG_DIR="$BATS_TEST_TMPDIR/azd-cache"
  REAL_GUM=$(command -v gum)
  mkdir "$AZURE_CONFIG_DIR" "$AZD_CONFIG_DIR"
  printf '{"environments":[{"Name":"fixture","IsDefault":true}],"targets":{}}\n' >"$MENU_STATE"
  cat >"$TOOLS/gum" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  choose)
    selected=false
    for arg in "$@"; do
      if [[ "$selected" == true ]]; then printf 'region suggestion=%s\n' "$arg" >>"$TOOL_LOG"; break; fi
      [[ "$arg" != --selected ]] || selected=true
    done
    IFS= read -r choice <"$MENU_CHOICES"
    [[ -n "$choice" ]] || exit 1
    sed -i '1d' "$MENU_CHOICES"
    printf '%s\n' "$choice" ;;
  input)
    case "$3" in
      'New resource group name') printf 'group suggestion=%s\n' "$5" >>"$TOOL_LOG"; printf '%s\n' "${MENU_GROUP_NAME:-$5}" ;;
      'Application region (blank uses saved/default region)') printf '%s\n' "${MENU_ESTIMATE_REGION-}" ;;
      *) printf '%s\n' "${MENU_INPUT:-dev}" ;;
    esac ;;
  confirm)
    printf 'confirm %s\n' "$2" >>"$TOOL_LOG"
    if [[ "$2" == 'Select a subscription'* ]]; then [[ "${OFFER_TARGETS:-false}" == true ]]
    else [[ "${SAVE_TARGETS:-true}" == true ]]; fi ;;
  *) exec "$REAL_GUM" "$@" ;;
esac
STUB
  cat >"$TOOLS/az" <<'STUB'
#!/usr/bin/env bash
printf 'az %s\n' "$*" >>"$TOOL_LOG"
case "$*" in
  login*)
    [[ -t 0 && -t 1 && -t 2 ]] || exit 8
    touch "$AZURE_CONFIG_DIR/test-login" ;;
  'account list '*)
    [[ "${AZURE_MENU_FAIL:-}" != subscriptions ]] || exit 7
    if [[ -n "${MENU_SUBSCRIPTIONS+x}" ]]; then printf '%s\n' "$MENU_SUBSCRIPTIONS"
    else printf '%s\n' '[{"id":"11111111-1111-1111-1111-111111111111","tenantId":"22222222-2222-2222-2222-222222222222","name":"First","state":"Enabled"},{"id":"33333333-3333-3333-3333-333333333333","tenantId":"44444444-4444-4444-4444-444444444444","name":"Other tenant","state":"Enabled"}]'; fi ;;
  'group list '*)
    [[ "${AZURE_MENU_FAIL:-}" != groups ]] || exit 7
    if [[ -n "${MENU_GROUPS+x}" ]]; then printf '%s\n' "$MENU_GROUPS"
    else printf '%s\n' '[{"name":"rg-team"}]'; fi ;;
  'account set --subscription '*)
    printf '%s\n' "$4" >"$AZURE_CONFIG_DIR/test-subscription" ;;
  'group create '*)
    [[ "${AZURE_MENU_FAIL:-}" != create-group ]] || exit 7
    touch "$AZURE_CONFIG_DIR/test-group-created" ;;
  *) exit 9 ;;
esac
STUB
  cat >"$TOOLS/azd" <<'STUB'
#!/usr/bin/env bash
printf 'azd %s\n' "$*" >>"$TOOL_LOG"
if [[ "$1" == --cwd ]]; then [[ "$2" == "$TEST_ROOT" ]] || exit 8; shift 2; fi
case "$*" in
  'auth login '*)
    [[ -t 0 && -t 1 && -t 2 ]] || exit 8
    touch "$AZD_CONFIG_DIR/test-login" ;;
  'env list '*)
    [[ "${AZURE_MENU_FAIL:-}" != environments ]] || exit 7
    jq '.environments' "$MENU_STATE" ;;
  'env get-values --environment '*)
    [[ "${AZURE_MENU_FAIL:-}" != env-read ]] || exit 7
    jq -r '.targets + {AZURE_ENV_NAME:(.selected // "fixture")} | to_entries[] | "\(.key)=\(.value | tojson)"' "$MENU_STATE" ;;
  'env new '*)
    jq --arg name "$3" '.environments |= (map(.IsDefault=false) + [{Name:$name,IsDefault:true}])' "$MENU_STATE" >"$MENU_STATE.next"
    mv "$MENU_STATE.next" "$MENU_STATE" ;;
  'env set '*)
    [[ "${AZURE_MENU_FAIL:-}" != save ]] || exit 7
    for pair in "$@"; do
      [[ "$pair" == *=* ]] || continue
      jq --arg key "${pair%%=*}" --arg value "${pair#*=}" '.targets[$key]=$value' "$MENU_STATE" >"$MENU_STATE.next"
      mv "$MENU_STATE.next" "$MENU_STATE"
    done ;;
  'env select '*)
    jq --arg name "$3" '.selected=$name | .environments |= map(.IsDefault=(.Name==$name))' "$MENU_STATE" >"$MENU_STATE.next"
    mv "$MENU_STATE.next" "$MENU_STATE" ;;
  *) exit 9 ;;
esac
STUB
  chmod +x "$TOOLS/gum" "$TOOLS/az" "$TOOLS/azd"
}

@test "diagnose folds passing checks and tables only failures and unknowns" {
  export AZD_VALUES='AZURE_LOCATION="eastus"'
  run "$CLI" diagnose --no-progress
  [ "$status" -eq 1 ]
  [[ "$output" == *'PASS: '*' checks passed.'* ]]
  [[ "$output" == *'STATUS   CHECK'*'DETAIL'* ]]
  [[ "$output" == *'FAIL     application region'* ]]
  [[ "$output" == *'UNKNOWN  online checks'* ]]
  [[ "$output" == *'Use --verbose for remediation steps.'* &&
     "$output" != *'Effective settings'* && "$output" != *'Help links'* && "$output" != *'Azure portal'* &&
     "$output" != *'Azure Dashboard'* ]]
  [[ "$output" != *'PASS     git'* ]]
  printf '%s\n' "$output" | sed '/^Help links/,$d' | awk 'length > 80 { exit 1 }'

  local version
  version=$("$CLI" version --output json | jq -er .version)
  run env TERM=xterm-256color script -qec 'stty cols 80 rows 30; "$CLI" diagnose --no-progress --no-color' /dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"$version | AZURE WORKSPACE | "$'\033]8;;https://portal.azure.com/#dashboard\033\\Azure Dashboard\033]8;;\033\\'* ]]
  plain=$(plain_terminal)
  [[ "$plain" == *'azEthel'* && "$plain" != *'+-------------------------------------+'* && "$plain" != *'Azure portal'* ]]
  [[ "$plain" == *'PASS: '*' checks passed.'* ]]
  [[ "$plain" == *'│ Status'*'│ Check'*'│ Detail'* ]]
  [[ "$plain" == *'│ FAIL'*'application region'* ]]
  [[ "$plain" == *'│ UNKNOWN'*'online checks'* ]]
  [[ "$plain" != *'### PASS'* ]]
  printf '%s' "$plain" | jq -Rse 'split("\n") | all(.[]; length <= 80)'
}

@test "[heavy] diagnose colors statuses and ends with clickable documentation links" {
  export AZD_VALUES='AZURE_LOCATION="eastus"'
  run env -u NO_COLOR TERM=xterm-256color script -qec 'stty cols 100 rows 30; "$CLI" diagnose --no-progress --verbose' /dev/null
  [ "$status" -eq 1 ]
  printf '%s' "$output" | jq -Rse '
    test("\u001b\\[[0-9;]*mFAIL") and test("\u001b\\[[0-9;]*mUNKNOWN") and
    test("\u001b\\[[0-9;]*mPASS") and
    contains("\u001b]8;;https://learn.microsoft.com/")'
  plain=$(plain_terminal)
  [[ "$plain" == *'Next steps'*'Select an allowed EU region'*'Help links'* ]]
  [[ "$plain" != *'Operator -'* ]]
  printf '%s' "$output" | jq -Rse 'test("\u001b\\[[0-9;]*m[0-9]+\\. ")'
  run env NO_COLOR=1 TERM=xterm-256color script -qec 'stty cols 80 rows 30; "$CLI" diagnose --no-progress' /dev/null
  [ "$status" -eq 1 ]
  ! printf '%s' "$output" | grep -qE $'\033\\[[0-9;]*(38|48|91|92|93)[;m:]'
}

@test "Bubble Tea menu opens guided setup in the alternate screen and restores the terminal" {
  local version
  version=$("$CLI" version --output json | jq -er .version)
  run bash -o pipefail -c '{ sleep 0.3; printf "\r"; sleep 0.2; printf "q"; } |
    TERM=xterm-256color timeout 8 script -qec '\''stty cols 100 rows 30; "$CLI" ui --no-progress --no-color'\'' /dev/null'
  [ "$status" -eq 0 ]
  [[ "$output" == *"azEthel $version"* ]]
  [[ "$output" == *$'\033[?1049h'* && "$output" == *$'\033[?1049l'* ]]
  [[ "$output" == *'Guided setup'* && "$output" == *'Check workload deployment (read-only)'* &&
     "$output" == *'Deploy workloads (optional; billable)'* ]]
  ! grep -Eq '^az |^azd (auth|env (set|new|select))' "$TOOL_LOG"
}

@test "Bubble Tea Save & exit is selectable and restores the terminal" {
  run bash -o pipefail -c '{ sleep 0.3; printf "jjjjjjjjjjjjjjjjjjjj\r"; } |
    TERM=xterm-256color timeout 8 script -qec '\''stty cols 100 rows 30; "$CLI" ui --no-progress --no-color'\'' /dev/null'
  [ "$status" -eq 0 ]
  [[ "$output" == *'Save & exit'* && "$output" == *$'\033[?1049l'* ]]
  ! grep -Eq '^az |^azd (auth|env (set|new|select))' "$TOOL_LOG"
}

@test "[heavy] workload menu runs read-only checks and requires explicit rollout confirmation" {
  export AZD_VALUES=$'AZURE_ENV_NAME="fixture"\nAZURE_RESOURCE_GROUP="rg-fixture"\nAKS_CLUSTER_NAME="aks-fixture"'
  cat >>"$TEST_ROOT/scripts/commands/deploy.sh" <<'STUB'
deploy_check_target() { return 0; }
deploy_release() { touch "$TEST_ROOT/release-started"; printf 'Fixture rollout completed.\n'; }
STUB
  cat >"$TEST_ROOT/scripts/commands/refs.sh" <<'STUB'
source_manifest_validate() { :; }
source_resolve() { SOURCE_COMMIT=0123456789012345678901234567890123456789; }
STUB
  run bash -o pipefail -c '{
    sleep 0.4; printf "jjjjjjjjj\r"
    sleep 1.5; printf "\rq"
  } | TERM=xterm-256color timeout 8 script -qec '\''stty cols 100 rows 30; "$CLI" ui --no-progress --no-color'\'' /dev/null'
  [ "$status" -eq 0 ]
  [[ "$output" == *'Read-only preflight completed'* ]]
  [ ! -e "$TEST_ROOT/release-started" ]

  run bash -o pipefail -c '{
    sleep 0.4; printf "jjjjjjjjjj\r"
    sleep 1.5; printf "\r"
    sleep 0.6
    [[ ! -e "$TEST_ROOT/release-started" ]] || exit 1
    printf "r"
    sleep 1.5; printf "\033[B\r"
    sleep 0.7; printf "q"
  } | TERM=xterm-256color timeout 10 script -qec '\''stty cols 100 rows 30; "$CLI" ui --no-progress --no-color'\'' /dev/null'
  [ "$status" -eq 0 ]
  [[ "$output" == *'Deploy to aks-fixture in rg-fixture (fixture)'* &&
     "$output" == *'public HTTPS'* && "$output" == *'Fixture rollout completed.'* ]]
  [ -e "$TEST_ROOT/release-started" ]
}

@test "[heavy] Bubble Tea teardown requires matching typed group consent before deletion" {
  export AZD_VALUES=$'AZURE_ENV_NAME="fixture"\nAZURE_RESOURCE_GROUP="rg-fixture"\nAZURE_SUBSCRIPTION_ID="11111111-1111-1111-1111-111111111111"\nAZURE_TENANT_ID="22222222-2222-2222-2222-222222222222"'
  cat >"$TOOLS/az" <<'STUB'
#!/usr/bin/env bash
printf 'az %s\n' "$*" >>"$TOOL_LOG"
case "$*" in
  'account show '*)
    printf '{"id":"11111111-1111-1111-1111-111111111111","tenantId":"22222222-2222-2222-2222-222222222222","state":"Enabled"}\n' ;;
  *) exit 9 ;;
esac
STUB
  run bash -o pipefail -c '{
    sleep 0.4; printf "jjjjjjjjjjj\r"
    sleep 0.7; printf "wrong-group\r"
    sleep 0.4; printf "q"
  } | TERM=xterm-256color timeout 8 script -qec '\''stty cols 100 rows 30; "$CLI" ui --no-progress --no-color'\'' /dev/null'
  [ "$status" -eq 0 ]
  compact=$(plain_terminal | tr -d '[:space:]')
  [[ "$compact" == *'Typetheresourcegroupnametoconfirm'* && "$compact" == *'confirmationdidnotmatch'* ]]
  ! grep -Eq '^az group (exists|delete)|^azd env set' "$TOOL_LOG"
}

@test "UI settings use selected azd values and omit IDs and secrets" {
  export AZD_VALUES=$'AZURE_ENV_NAME="dev"\nAZURE_RESOURCE_GROUP="rg-team"\nAZURE_LOCATION="northeurope"\nAZURE_AI_LOCATION="francecentral"\nAZURE_SUBSCRIPTION_ID="sensitive-id"\nPOSTGRES_ADMIN_PASSWORD="secret-value"'
  run bash "$TEST_ROOT/scripts/tui-task.sh" settings
  [ "$status" -eq 0 ]
  jq -e '. == {environment:"dev",group:"rg-team",region:"northeurope",ai_region:"francecentral"}' <<<"$output"
  [[ "$output" != *sensitive-id* && "$output" != *secret-value* ]]
  export AZD_VALUES=$'AZURE_ENV_NAME="dev"\nAZURE_LOCATION="unterminated'
  run bash "$TEST_ROOT/scripts/tui-task.sh" settings
  [ "$status" -ne 0 ]
  [[ "$output" == *'invalid quoted value'* && "$output" != *'"region"'* ]]
}

@test "Bubble Tea shows selected settings in its persistent header" {
  export AZD_VALUES=$'AZURE_ENV_NAME="dev"\nAZURE_RESOURCE_GROUP="rg-team"\nAZURE_LOCATION="northeurope"\nAZURE_AI_LOCATION="francecentral"'
  export HEADER_OUTPUT="$BATS_TEST_TMPDIR/header-output"
  : >"$HEADER_OUTPUT"
  run bash -o pipefail -c '{
    for ((i=0; i<100; i++)); do
      if grep -Fq "dev" "$HEADER_OUTPUT" && grep -Fq "rg-team" "$HEADER_OUTPUT" &&
        grep -Fq "northeurope" "$HEADER_OUTPUT" && grep -Fq "francecentral" "$HEADER_OUTPUT"; then
        printf "q"
        exit 0
      fi
      sleep 0.05
    done
    exit 1
  } | TERM=xterm-256color timeout 8 script -qec '\''stty cols 100 rows 30; "$CLI" ui --no-progress --no-color'\'' /dev/null | tee "$HEADER_OUTPUT"'
  [ "$status" -eq 0 ]
  [[ "$output" == *'dev'* && "$output" == *'rg-team'* &&
     "$output" == *'northeurope'* && "$output" == *'francecentral'* ]]
}

@test "[heavy] Bubble Tea renders shell setup prompts and saves only explicitly confirmed targets" {
  setup_target_menu
  run bash -o pipefail -c '{
    sleep 0.4; printf "jj\r"
    sleep 0.5; printf "\r"
    sleep 0.5; printf "\033[B\r"
    sleep 0.5; printf "\r"
    sleep 0.5; printf "\033[B\r"
    sleep 0.5; printf "q"
  } | TERM=xterm-256color timeout 10 script -qec '\''stty cols 100 rows 30; "$CLI" menu --no-progress --no-color'\'' /dev/null'
  [ "$status" -eq 0 ]
  jq -e '.targets.AZURE_RESOURCE_GROUP=="rg-team" and
    .targets.AZURE_SUBSCRIPTION_ID=="11111111-1111-1111-1111-111111111111" and
    .selected=="fixture"' "$MENU_STATE"
  [[ "$output" == *'Discovering Azure subscriptions'* && "$output" == *'Azure targets saved.'* ]]
  [ "$(grep -c 'env get-values --environment fixture --no-prompt$' "$TOOL_LOG")" -ge 2 ]
  ! grep -Eq '^az group create|provision|auth login' "$TOOL_LOG"
}

@test "[heavy] Bubble Tea releases and restores the terminal for native Azure sign-in" {
  setup_target_menu
  cat >"$TOOLS/az" <<'STUB'
#!/usr/bin/env bash
[[ -t 0 && -t 1 && -t 2 ]] || exit 8
printf 'native Azure login terminal\n'
printf 'az %s\n' "$*" >>"$TOOL_LOG"
STUB
  cat >"$TOOLS/azd" <<'STUB'
#!/usr/bin/env bash
[[ -t 0 && -t 1 && -t 2 ]] || exit 8
printf 'native azd login terminal\n'
printf 'azd %s\n' "$*" >>"$TOOL_LOG"
STUB
  chmod +x "$TOOLS/az" "$TOOLS/azd"
  run bash -o pipefail -c '{
    sleep 0.4; printf "j\r"
    sleep 0.4; printf "\r"
    sleep 0.4; printf "\r"
    sleep 0.4; printf "\r"
    sleep 0.4; printf "q"
  } | TERM=xterm-256color timeout 8 script -qec '\''stty cols 100 rows 30; "$CLI" ui --no-progress --no-color'\'' /dev/null'
  [ "$status" -eq 0 ]
  [[ "$output" == *'native Azure login terminal'* && "$output" == *'native azd login terminal'* ]]
  [[ "$output" == *$'\033[?1049h'* && "$output" == *$'\033[?1049l'* ]]
  grep -qx 'az login --use-device-code' "$TOOL_LOG"
  grep -qx 'azd auth login --use-device-code' "$TOOL_LOG"
  [[ "$output" != *'AZETHEL_TUI_SOCKET'* && "$output" != *'tenant.example'* ]]
}

@test "[heavy] Bubble Tea cancellation stops backend children and cleans private invocation files" {
  mkdir "$BATS_TEST_TMPDIR/runtime"
  export TMPDIR="$BATS_TEST_TMPDIR/runtime" TOOL_DELAY=5 CANCEL_PIDFILE="$BATS_TEST_TMPDIR/child.pid"
  cat >"$TOOLS/azd" <<'STUB'
#!/usr/bin/env bash
if [[ -z "${AZETHEL_TUI_SOCKET:-}" ]]; then
  if [[ "$*" == *'env list '* ]]; then printf '[{"Name":"fixture","IsDefault":true}]\n'
  else printf 'AZURE_ENV_NAME="fixture"\n'; fi
else
  printf '%s\n' "$$" >"$CANCEL_PIDFILE"
  exec sleep "$TOOL_DELAY"
fi
STUB
  chmod +x "$TOOLS/azd"
  run bash -o pipefail -c '{
    sleep 0.4; printf "jjjjj\r"
    for ((i=0; i<200; i++)); do
      [[ ! -s "$CANCEL_PIDFILE" ]] || break
      sleep 0.01
    done
    printf "\033"
    sleep 0.5; printf "q"
  } | TERM=xterm-256color timeout 8 script -qec '\''stty cols 100 rows 30; "$CLI" menu --no-color'\'' /dev/null'
  [ "$status" -eq 0 ]
  [ -s "$CANCEL_PIDFILE" ]
  child=$(cat "$CANCEL_PIDFILE")
  ! kill -0 "$child" 2>/dev/null
  [ -z "$(find "$TMPDIR" -mindepth 1 -print -quit)" ]
}

@test "native sign-in tasks keep terminal prompts and failures with the Azure tools" {
  cat >"$TOOLS/az" <<'STUB'
#!/usr/bin/env bash
[[ -t 0 && -t 1 && -t 2 ]] || exit 8
printf 'az %s\n' "$*" >>"$TOOL_LOG"
printf 'Native az prompt\n'
STUB
  cat >"$TOOLS/azd" <<'STUB'
#!/usr/bin/env bash
[[ -t 0 && -t 1 && -t 2 ]] || exit 8
printf 'azd %s\n' "$*" >>"$TOOL_LOG"
case "$*" in
  'auth login') printf 'Native azd error\n' >&2; exit 7 ;;
  'auth login --use-device-code') printf 'Native azd prompt\n' ;;
  *) exit 9 ;;
esac
STUB
  chmod +x "$TOOLS/az" "$TOOLS/azd"
  run env TERM=xterm-256color script -qec 'bash "$TEST_ROOT/scripts/tui-task.sh" login az "Device code" ""' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Native az prompt'* ]]
  run env TERM=xterm-256color script -qec 'bash "$TEST_ROOT/scripts/tui-task.sh" login azd Browser ""' /dev/null
  [ "$status" -eq 7 ]
  [[ "$output" == *'Native azd error'* && "$output" == *'azd sign-in exited with code 7'* ]]
  run env TERM=xterm-256color script -qec 'bash "$TEST_ROOT/scripts/tui-task.sh" login azd "Device code" ""' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Native azd prompt'* ]]
  grep -qx 'az login --use-device-code' "$TOOL_LOG"
  grep -qx 'azd auth login' "$TOOL_LOG"
  grep -qx 'azd auth login --use-device-code' "$TOOL_LOG"
}

@test "menu selects a subscription tenant and resource group and persists confirmed azd targets" {
  setup_target_menu
  printf '%s\n' '33333333-3333-3333-3333-333333333333' \
    'group:rg-team' 'environment:fixture' >"$MENU_CHOICES"
  run bash -c 'cd /tmp; bash "$TEST_ROOT/scripts/tui-task.sh" targets'
  [ "$status" -eq 0 ]
  [[ "$output" == *'Azure targets saved.'* ]]
  jq -e '.targets == {AZURE_SUBSCRIPTION_ID:"33333333-3333-3333-3333-333333333333",
    AZURE_TENANT_ID:"44444444-4444-4444-4444-444444444444",AZURE_RESOURCE_GROUP:"rg-team"} and .selected=="fixture"' "$MENU_STATE"
  [ "$(cat "$AZURE_CONFIG_DIR/test-subscription")" = 33333333-3333-3333-3333-333333333333 ]
  grep -q '^az group list --subscription 33333333-' "$TOOL_LOG"
  ! grep -Eq '^az login|auth login|provision|deployment group create|group create' "$TOOL_LOG"

  cp "$MENU_STATE" "$MENU_STATE.saved"
  : >"$TOOL_LOG"
  printf '%s\n' '11111111-1111-1111-1111-111111111111' \
    'group:rg-team' 'environment:fixture' >"$MENU_CHOICES"
  export SAVE_TARGETS=false
  run bash "$TEST_ROOT/scripts/tui-task.sh" targets
  [ "$status" -eq 130 ]
  [[ "$output" == *'Cancelled. No targets were changed.'* ]]
  cmp "$MENU_STATE" "$MENU_STATE.saved"
  ! grep -Eq 'account set|env (new|set|select)' "$TOOL_LOG"
}

@test "menu suggests and creates a resource group only after confirmation and saves it" {
  jq '.data.DEFAULT_AZURE_LOCATION="northeurope"' "$TEST_ROOT/config/settings.json" >"$TEST_ROOT/config/settings.next"
  mv "$TEST_ROOT/config/settings.next" "$TEST_ROOT/config/settings.json"
  setup_target_menu
  export MENU_GROUPS='[]' SAVE_TARGETS=false
  printf '%s\n' '11111111-1111-1111-1111-111111111111' \
    'new' 'westeurope' 'environment:fixture' >"$MENU_CHOICES"
  run bash "$TEST_ROOT/scripts/tui-task.sh" targets
  [ "$status" -eq 130 ]
  [[ "$output" == *'Cancelled. No targets were changed.'* ]]
  grep -qx 'group suggestion=rg-azethel' "$TOOL_LOG"
  grep -qx 'region suggestion=northeurope' "$TOOL_LOG"
  grep -q '^confirm Create this Azure resource group' "$TOOL_LOG"
  ! grep -Eq '^az group create|^az account set|env (new|set|select)' "$TOOL_LOG"

  export SAVE_TARGETS=true
  : >"$TOOL_LOG"
  printf '%s\n' '11111111-1111-1111-1111-111111111111' \
    'new' 'westeurope' 'environment:fixture' >"$MENU_CHOICES"
  run bash "$TEST_ROOT/scripts/tui-task.sh" targets
  [ "$status" -eq 0 ]
  [[ "$output" == *'Azure targets saved.'* ]]
  [ -f "$AZURE_CONFIG_DIR/test-group-created" ]
  grep -qx 'az group create --name rg-azethel --location westeurope --subscription 11111111-1111-1111-1111-111111111111 --output none --only-show-errors' "$TOOL_LOG"
  jq -e '.targets.AZURE_RESOURCE_GROUP=="rg-azethel" and .selected=="fixture"' "$MENU_STATE"
}

@test "[heavy] resource group creation failures and invalid input never save targets" {
  setup_target_menu
  export MENU_GROUPS='[]' AZURE_MENU_FAIL=create-group
  printf '%s\n' '11111111-1111-1111-1111-111111111111' 'new' 'westeurope' 'environment:fixture' >"$MENU_CHOICES"
  run bash "$TEST_ROOT/scripts/tui-task.sh" targets
  [ "$status" -eq 7 ]
  [[ "$output" == *'Error: az exited with code 7'* && "$output" != *'Azure targets saved.'* ]]
  ! grep -Eq '^az account set|env (new|set|select)' "$TOOL_LOG"

  unset AZURE_MENU_FAIL
  export MENU_GROUP_NAME='invalid.'
  : >"$TOOL_LOG"
  printf '%s\n' '11111111-1111-1111-1111-111111111111' 'new' >"$MENU_CHOICES"
  run bash "$TEST_ROOT/scripts/tui-task.sh" targets
  [ "$status" -eq 1 ]
  [[ "$output" == *'Error: choose a valid, unused resource group name'* ]]
  ! grep -Eq '^az group create|^az account set|env (new|set|select)' "$TOOL_LOG"

  unset MENU_GROUP_NAME
  : >"$TOOL_LOG"
  printf '%s\n' '11111111-1111-1111-1111-111111111111' 'new' 'eastus' >"$MENU_CHOICES"
  run bash "$TEST_ROOT/scripts/tui-task.sh" targets
  [ "$status" -eq 1 ]
  [[ "$output" == *'Error: the selected region is not in the EU policy'* ]]
  ! grep -Eq '^az group create|^az account set|env (new|set|select)' "$TOOL_LOG"
}

@test "[heavy] custom group region is used for a new environment and partial setup is reported" {
  setup_target_menu
  export MENU_GROUPS='[]' MENU_GROUP_NAME=rg-myapp AZURE_MENU_FAIL=save
  printf '%s\n' '11111111-1111-1111-1111-111111111111' 'new' 'northeurope' 'new' >"$MENU_CHOICES"
  run bash "$TEST_ROOT/scripts/tui-task.sh" targets
  [ "$status" -eq 7 ]
  [[ "$output" == *'Setup may be partial'* && "$output" == *'Change record:'* && "$output" != *'What changed'* ]]
  [ -f "$AZURE_CONFIG_DIR/test-group-created" ]
  grep -q '^az group create --name rg-myapp --location northeurope ' "$TOOL_LOG"
  grep -q 'env new dev .*--location northeurope --no-prompt' "$TOOL_LOG"
  ! grep -q 'group delete\|env select' "$TOOL_LOG"
}

@test "menu selects and remembers application and AI regions in the selected environment" {
  setup_target_menu
  printf '%s\n' 'northeurope' 'francecentral' >"$MENU_CHOICES"
  run bash -c 'cd /tmp; bash "$TEST_ROOT/scripts/tui-task.sh" locations'
  [ "$status" -eq 0 ]
  [[ "$output" == *'Locations saved.'* ]]
  jq -e '.targets.AZURE_LOCATION=="northeurope" and .targets.AZURE_AI_LOCATION=="francecentral"' "$MENU_STATE"
  [ "$(grep -c '^region suggestion=swedencentral$' "$TOOL_LOG")" -eq 2 ]
  ! grep -Eq '^az group create|^az account set|provision' "$TOOL_LOG"
  run "$CLI" diagnose --output json
  [ "$status" -eq 1 ]
  printf '%s\n' "$output" | jq -e '
    any(.settings[]; .name=="AZURE_LOCATION" and .value=="northeurope" and .source=="environment") and
    any(.settings[]; .name=="AZURE_AI_LOCATION" and .value=="francecentral" and .source=="environment")' >/dev/null

  : >"$TOOL_LOG"
  export SAVE_TARGETS=false
  printf '%s\n' 'swedencentral' 'italynorth' >"$MENU_CHOICES"
  run bash "$TEST_ROOT/scripts/tui-task.sh" locations
  [ "$status" -eq 130 ]
  [[ "$output" == *'Cancelled. No locations were changed.'* ]]
  grep -qx 'region suggestion=northeurope' "$TOOL_LOG"
  grep -qx 'region suggestion=francecentral' "$TOOL_LOG"
  jq -e '.targets.AZURE_LOCATION=="northeurope" and .targets.AZURE_AI_LOCATION=="francecentral"' "$MENU_STATE"
  ! grep -q 'env set' "$TOOL_LOG"
}

@test "[heavy] location selection rejects invalid regions and unavailable environments without saving" {
  setup_target_menu
  printf '%s\n' 'eastus' >"$MENU_CHOICES"
  run bash "$TEST_ROOT/scripts/tui-task.sh" locations
  [ "$status" -eq 1 ]
  [[ "$output" == *'Error: the selected region is not in the EU policy.'* ]]
  ! grep -q 'env set' "$TOOL_LOG"
  export AZURE_MENU_FAIL=env-read
  : >"$TOOL_LOG"
  run bash "$TEST_ROOT/scripts/tui-task.sh" locations
  [ "$status" -eq 1 ]
  [[ "$output" == *'Error: cannot read the selected azd environment'* ]]
  ! grep -q 'env set' "$TOOL_LOG"
}

@test "[heavy] menu creates an azd environment and fails closed on discovery or save errors" {
  setup_target_menu
  printf '%s\n' '11111111-1111-1111-1111-111111111111' \
    'group:rg-team' 'new' >"$MENU_CHOICES"
  run bash "$TEST_ROOT/scripts/tui-task.sh" targets
  [ "$status" -eq 0 ]
  jq -e '.selected=="dev" and any(.environments[]; .Name=="dev")' "$MENU_STATE"
  local failure
  for failure in subscriptions groups environments save; do
    export AZURE_MENU_FAIL=$failure
    : >"$TOOL_LOG"
    case "$failure" in
      subscriptions) : >"$MENU_CHOICES" ;;
      groups) printf '%s\n' '11111111-1111-1111-1111-111111111111' >"$MENU_CHOICES" ;;
      environments) printf '%s\n' '11111111-1111-1111-1111-111111111111' 'group:rg-team' >"$MENU_CHOICES" ;;
      save) printf '%s\n' '11111111-1111-1111-1111-111111111111' 'group:rg-team' 'environment:fixture' >"$MENU_CHOICES" ;;
    esac
    run bash "$TEST_ROOT/scripts/tui-task.sh" targets
    [ "$status" -eq 1 ] || [ "$status" -eq 7 ]
    [[ "$output" == *'Error:'* && "$output" != *'Azure targets saved.'* ]]
    ! grep -q 'env select' "$TOOL_LOG"
    if [[ "$failure" != save ]]; then ! grep -Eq 'account set|env (set|new)' "$TOOL_LOG"; fi
  done
}

@test "tenant-specific UI logins use persistent native cache locations across CLI sessions" {
  setup_target_menu
  export MENU_INPUT=tenant.example OFFER_TARGETS=true
  run env TERM=xterm-256color script -qec 'bash "$TEST_ROOT/scripts/tui-task.sh" login az "Device code" tenant.example &&
    bash "$TEST_ROOT/scripts/tui-task.sh" login azd "Device code" tenant.example' /dev/null
  [ "$status" -eq 0 ]
  [ -f "$AZURE_CONFIG_DIR/test-login" ]
  [ -f "$AZD_CONFIG_DIR/test-login" ]
  grep -qx 'az login --use-device-code --tenant tenant.example' "$TOOL_LOG"
  grep -qx 'azd auth login --use-device-code --tenant-id tenant.example' "$TOOL_LOG"
  printf '%s\n' '11111111-1111-1111-1111-111111111111' 'group:rg-team' 'environment:fixture' >"$MENU_CHOICES"
  run bash "$TEST_ROOT/scripts/tui-task.sh" targets
  [ "$status" -eq 0 ]
  jq -e '.selected=="fixture" and .targets.AZURE_TENANT_ID=="22222222-2222-2222-2222-222222222222"' "$MENU_STATE"
  : >"$TOOL_LOG"
  printf '%s\n' '11111111-1111-1111-1111-111111111111' \
    'group:rg-team' 'environment:fixture' >"$MENU_CHOICES"
  run bash "$TEST_ROOT/scripts/tui-task.sh" targets
  [ "$status" -eq 0 ]
  [[ "$output" == *'Azure targets saved.'* ]]
  [ -f "$AZURE_CONFIG_DIR/test-login" ]
  [ -f "$AZD_CONFIG_DIR/test-login" ]
  ! grep -Eq '^az login|auth login|logout' "$TOOL_LOG"
}

@test "[heavy] target selection rejects incomplete discovery data before changing local targets" {
  setup_target_menu
  local response
  for response in '[]' '{}' '[{"id":"invalid","tenantId":"invalid","name":"wrong","state":"Enabled"}]'; do
    export MENU_SUBSCRIPTIONS=$response
    : >"$TOOL_LOG"
    : >"$MENU_CHOICES"
    run bash "$TEST_ROOT/scripts/tui-task.sh" targets
    [ "$status" -eq 1 ]
    [[ "$output" == *'Error: no unambiguous enabled subscriptions'* && "$output" != *'Azure targets saved.'* ]]
    ! grep -Eq 'account set|env (new|set|select)|group list' "$TOOL_LOG"
  done
  unset MENU_SUBSCRIPTIONS
  export MENU_GROUPS='{}'
  printf '%s\n' '11111111-1111-1111-1111-111111111111' >"$MENU_CHOICES"
  : >"$TOOL_LOG"
  run bash "$TEST_ROOT/scripts/tui-task.sh" targets
  [ "$status" -eq 1 ]
  [[ "$output" == *'Error: invalid or ambiguous resource group list'* ]]
  ! grep -Eq 'account set|env (new|set|select)' "$TOOL_LOG"
}

@test "[heavy] real Gum honors narrow width, no-color, and default help" {
  run env TERM=xterm-256color script -qec 'stty cols 32 rows 30; "$CLI" diagnose --no-color --no-progress' /dev/null
  [ "$status" -eq 1 ]
  plain=$(plain_terminal)
  printf '%s' "$plain" | jq -Rse 'split("\n") | all(.[]; length <= 32)'
  if printf '%s' "$output" | grep -qE $'\033\\[[0-9;]*(38|48)[;:]'; then return 1; fi
  run env TERM=xterm-256color script -qec 'stty cols 80 rows 30; "$CLI"' /dev/null
  [ "$status" -eq 0 ]
  plain=$(plain_terminal)
  [[ "$plain" == *Usage* && "$plain" != *'Readiness checks'* ]]
}

@test "[heavy] real Gum animates actual work and cancellation cleans invocation files" {
  export TOOL_DELAY=0.15
  run env TERM=xterm-256color script -qec 'stty cols 80 rows 30; "$CLI" diagnose' /dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *'Checking local prerequisites'* ]]
  mkdir "$BATS_TEST_TMPDIR/runtime"
  export TMPDIR="$BATS_TEST_TMPDIR/runtime" TOOL_DELAY=5 CANCEL_PIDFILE="$BATS_TEST_TMPDIR/child.pid"
  run bash -c '{ sleep 0.4; printf "\003"; } | TERM=xterm-256color timeout 4 script -qec '\''stty cols 80 rows 30; "$CLI" diagnose'\'' /dev/null'
  [ "$status" -eq 130 ]
  [ -z "$(find "$TMPDIR" -mindepth 1 -print -quit)" ]
  [ -f "$CANCEL_PIDFILE" ]
  child=$(cat "$CANCEL_PIDFILE")
  ! kill -0 "$child" 2>/dev/null
}
