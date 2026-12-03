#!/usr/bin/env bats
load test_helper
setup() { setup_cli; }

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
  'env get-values')
    [[ "${AZURE_MENU_FAIL:-}" != env-read ]] || exit 7
    jq -r '.targets + {AZURE_ENV_NAME:(.selected // "fixture")} | to_entries[] | "\(.key)=\(.value | tojson)"' "$MENU_STATE" ;;
  'env new '*)
    jq --arg name "$3" '.environments += [{Name:$name,IsDefault:false}]' "$MENU_STATE" >"$MENU_STATE.next"
    mv "$MENU_STATE.next" "$MENU_STATE" ;;
  'env set '*)
    [[ "${AZURE_MENU_FAIL:-}" != save ]] || exit 7
    for pair in "$@"; do
      [[ "$pair" == *=* ]] || continue
      jq --arg key "${pair%%=*}" --arg value "${pair#*=}" '.targets[$key]=$value' "$MENU_STATE" >"$MENU_STATE.next"
      mv "$MENU_STATE.next" "$MENU_STATE"
    done ;;
  'env select '*)
    jq --arg name "$3" '.selected=$name' "$MENU_STATE" >"$MENU_STATE.next"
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
  [[ "$output" != *'PASS     git'* ]]
  printf '%s\n' "$output" | sed '/^Help links/,$d' | awk 'length > 80 { exit 1 }'

  run env TERM=xterm-256color script -qec 'stty cols 80 rows 30; "$CLI" diagnose --no-progress --no-color' /dev/null
  [ "$status" -eq 1 ]
  plain=$(plain_terminal)
  [[ "$plain" == *'PASS: '*' checks passed.'* ]]
  [[ "$plain" == *'│ Status'*'│ Check'*'│ Detail'* ]]
  [[ "$plain" == *'│ FAIL'*'application region'* ]]
  [[ "$plain" == *'│ UNKNOWN'*'online checks'* ]]
  [[ "$plain" != *'### PASS'* ]]
  printf '%s' "$plain" | jq -Rse 'split("\n") | all(.[]; length <= 80)'
}

@test "[heavy] diagnose colors statuses and ends with clickable documentation links" {
  export AZD_VALUES='AZURE_LOCATION="eastus"'
  run env -u NO_COLOR TERM=xterm-256color script -qec 'stty cols 100 rows 30; "$CLI" diagnose --no-progress' /dev/null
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

@test "[heavy] real Gum renders menu selection once and skips empty report sections" {
  export REAL_GUM
  REAL_GUM=$(command -v gum)
  export MENU_CHOICE_COUNT="$BATS_TEST_TMPDIR/menu-count"
  cat >"$TOOLS/gum" <<'STUB'
#!/usr/bin/env bash
if [[ "$1" == choose ]]; then
  if [[ ! -f "$MENU_CHOICE_COUNT" ]]; then touch "$MENU_CHOICE_COUNT"; printf 'Check readiness\n'
  else printf 'Exit\n'; fi
else exec "$REAL_GUM" "$@"; fi
STUB
  chmod +x "$TOOLS/gum"
  run env TERM=xterm-256color script -qec 'stty cols 80 rows 30; "$CLI" ui --no-progress' /dev/null
  [ "$status" -eq 0 ]
  plain=$(plain_terminal)
  [ "$(printf '%s' "$plain" | grep -c '_____ _   _')" -eq 1 ]
  [[ "$plain" == *'Ethel on Azure / command line tools'* && "$plain" == *'Readiness checks'* &&
     "$plain" == *'The selected command exited with code 1.'* ]]
  [[ "$plain" != *'no input provided'* ]]
}

@test "menu runs native Azure sign-ins on the terminal and returns after checks and failures" {
  export REAL_GUM MENU_CHOICES="$BATS_TEST_TMPDIR/menu-choices"
  REAL_GUM=$(command -v gum)
  printf '%s\n' 'Sign in to Azure' 'Azure CLI (az)' 'Device code' \
    'Sign in to Azure' 'Azure Developer CLI (azd)' 'Browser' \
    'Sign in to Azure' 'Azure Developer CLI (azd)' 'Device code' \
    'Check readiness' 'Exit' >"$MENU_CHOICES"
  cat >"$TOOLS/gum" <<'STUB'
#!/usr/bin/env bash
if [[ "$1" == choose ]]; then
  IFS= read -r choice <"$MENU_CHOICES"
  [[ -n "$choice" ]] || exit 1
  sed -i '1d' "$MENU_CHOICES"
  printf '%s\n' "$choice"
elif [[ "$1" == input ]]; then
  printf '\n'
elif [[ "$1" == confirm ]]; then
  exit 1
else exec "$REAL_GUM" "$@"; fi
STUB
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
  chmod +x "$TOOLS/gum" "$TOOLS/az" "$TOOLS/azd"
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 80 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
  plain=$(plain_terminal)
  [[ "$plain" == *'Native az prompt'* && "$plain" == *'Native azd error'* &&
     "$plain" == *'azd sign-in exited with code 7'* && "$plain" == *'Native azd prompt'* &&
     "$plain" == *'Readiness checks'* && "$plain" == *'The selected command exited with code 1.'* ]]
  grep -qx 'az login --use-device-code' "$TOOL_LOG"
  grep -qx 'azd auth login' "$TOOL_LOG"
  grep -qx 'azd auth login --use-device-code' "$TOOL_LOG"
  [ ! -s "$MENU_CHOICES" ]
}

@test "menu selects a subscription tenant and resource group and persists confirmed azd targets" {
  setup_target_menu
  printf '%s\n' 'Select Azure targets' '33333333-3333-3333-3333-333333333333' \
    'group:rg-team' 'environment:fixture' 'Exit' >"$MENU_CHOICES"
  run env TERM=xterm-256color timeout 30 script -qec 'cd /tmp; stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Azure targets saved.'* ]]
  jq -e '.targets == {AZURE_SUBSCRIPTION_ID:"33333333-3333-3333-3333-333333333333",
    AZURE_TENANT_ID:"44444444-4444-4444-4444-444444444444",AZURE_RESOURCE_GROUP:"rg-team"} and .selected=="fixture"' "$MENU_STATE"
  [ "$(cat "$AZURE_CONFIG_DIR/test-subscription")" = 33333333-3333-3333-3333-333333333333 ]
  grep -q '^az group list --subscription 33333333-' "$TOOL_LOG"
  ! grep -Eq '^az login|auth login|provision|deployment group create|group create' "$TOOL_LOG"

  cp "$MENU_STATE" "$MENU_STATE.saved"
  : >"$TOOL_LOG"
  printf '%s\n' 'Select Azure targets' '11111111-1111-1111-1111-111111111111' \
    'group:rg-team' 'environment:fixture' 'Exit' >"$MENU_CHOICES"
  export SAVE_TARGETS=false
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" ui --no-progress' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Cancelled. No targets were changed.'* ]]
  cmp "$MENU_STATE" "$MENU_STATE.saved"
  ! grep -Eq 'account set|env (new|set|select)' "$TOOL_LOG"
}

@test "menu suggests and creates a resource group only after confirmation and saves it" {
  setup_target_menu
  export MENU_GROUPS='[]' SAVE_TARGETS=false
  printf '%s\n' 'Select Azure targets' '11111111-1111-1111-1111-111111111111' \
    'new' 'westeurope' 'environment:fixture' 'Exit' >"$MENU_CHOICES"
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Cancelled. No targets were changed.'* ]]
  grep -qx 'group suggestion=rg-azethel' "$TOOL_LOG"
  grep -qx 'region suggestion=westeurope' "$TOOL_LOG"
  grep -q '^confirm Create this Azure resource group' "$TOOL_LOG"
  ! grep -Eq '^az group create|^az account set|env (new|set|select)' "$TOOL_LOG"

  export SAVE_TARGETS=true
  : >"$TOOL_LOG"
  printf '%s\n' 'Select Azure targets' '11111111-1111-1111-1111-111111111111' \
    'new' 'westeurope' 'environment:fixture' 'Exit' >"$MENU_CHOICES"
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Azure targets saved.'* ]]
  [ -f "$AZURE_CONFIG_DIR/test-group-created" ]
  grep -qx 'az group create --name rg-azethel --location westeurope --subscription 11111111-1111-1111-1111-111111111111 --output none --only-show-errors' "$TOOL_LOG"
  jq -e '.targets.AZURE_RESOURCE_GROUP=="rg-azethel" and .selected=="fixture"' "$MENU_STATE"
}

@test "[heavy] resource group creation failures and invalid input never save targets" {
  setup_target_menu
  export MENU_GROUPS='[]' AZURE_MENU_FAIL=create-group
  printf '%s\n' 'Select Azure targets' '11111111-1111-1111-1111-111111111111' 'new' 'westeurope' 'environment:fixture' 'Exit' >"$MENU_CHOICES"
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Error: az exited with code 7'* && "$output" != *'Azure targets saved.'* ]]
  ! grep -Eq '^az account set|env (new|set|select)' "$TOOL_LOG"

  unset AZURE_MENU_FAIL
  export MENU_GROUP_NAME='invalid.'
  : >"$TOOL_LOG"
  printf '%s\n' 'Select Azure targets' '11111111-1111-1111-1111-111111111111' 'new' 'Exit' >"$MENU_CHOICES"
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Error: choose a valid, unused resource group name'* ]]
  ! grep -Eq '^az group create|^az account set|env (new|set|select)' "$TOOL_LOG"

  unset MENU_GROUP_NAME
  : >"$TOOL_LOG"
  printf '%s\n' 'Select Azure targets' '11111111-1111-1111-1111-111111111111' 'new' 'eastus' 'Exit' >"$MENU_CHOICES"
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Error: the selected region is not in the EU policy'* ]]
  ! grep -Eq '^az group create|^az account set|env (new|set|select)' "$TOOL_LOG"
}

@test "[heavy] custom group region is used for a new environment and partial setup is reported" {
  setup_target_menu
  export MENU_GROUPS='[]' MENU_GROUP_NAME=rg-myapp AZURE_MENU_FAIL=save
  printf '%s\n' 'Select Azure targets' '11111111-1111-1111-1111-111111111111' 'new' 'northeurope' 'new' 'Exit' >"$MENU_CHOICES"
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'It will not be deleted if later setup fails.'* && "$output" == *'Setup may be partial'* ]]
  [ -f "$AZURE_CONFIG_DIR/test-group-created" ]
  grep -q '^az group create --name rg-myapp --location northeurope ' "$TOOL_LOG"
  grep -q 'env new dev .*--location northeurope --no-prompt' "$TOOL_LOG"
  ! grep -q 'group delete\|env select' "$TOOL_LOG"
}

@test "menu selects and remembers application and AI regions in the selected environment" {
  setup_target_menu
  printf '%s\n' 'Select locations' 'northeurope' 'francecentral' 'Exit' >"$MENU_CHOICES"
  run env TERM=xterm-256color timeout 30 script -qec 'cd /tmp; stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Locations saved.'* && "$output" == *'AI deployment is not implemented.'* ]]
  jq -e '.targets.AZURE_LOCATION=="northeurope" and .targets.AZURE_AI_LOCATION=="francecentral"' "$MENU_STATE"
  [ "$(grep -c '^region suggestion=westeurope$' "$TOOL_LOG")" -eq 2 ]
  ! grep -Eq '^az group create|^az account set|provision' "$TOOL_LOG"
  run "$CLI" diagnose --output json
  [ "$status" -eq 1 ]
  printf '%s\n' "$output" | jq -e '
    any(.settings[]; .name=="AZURE_LOCATION" and .value=="northeurope" and .source=="environment") and
    any(.settings[]; .name=="AZURE_AI_LOCATION" and .value=="francecentral" and .source=="environment")' >/dev/null

  : >"$TOOL_LOG"
  export SAVE_TARGETS=false
  printf '%s\n' 'Select locations' 'swedencentral' 'italynorth' 'Exit' >"$MENU_CHOICES"
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Cancelled. No locations were changed.'* ]]
  grep -qx 'region suggestion=northeurope' "$TOOL_LOG"
  grep -qx 'region suggestion=francecentral' "$TOOL_LOG"
  jq -e '.targets.AZURE_LOCATION=="northeurope" and .targets.AZURE_AI_LOCATION=="francecentral"' "$MENU_STATE"
  ! grep -q 'env set' "$TOOL_LOG"

  printf '%s\n' 'Estimate monthly costs' 'Exit' >"$MENU_CHOICES"
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
  plain=$(plain_terminal)
  [[ "$plain" == *'AZURE_LOCATION'*'northeurope'* ]]
}

@test "[heavy] location selection rejects invalid regions and unavailable environments without saving" {
  setup_target_menu
  printf '%s\n' 'Select locations' 'eastus' 'Exit' >"$MENU_CHOICES"
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Error: the selected region is not in the EU policy.'* ]]
  ! grep -q 'env set' "$TOOL_LOG"
  export AZURE_MENU_FAIL=env-read
  : >"$TOOL_LOG"
  printf '%s\n' 'Select locations' 'Exit' >"$MENU_CHOICES"
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *'Error: cannot read the selected azd environment'* ]]
  ! grep -q 'env set' "$TOOL_LOG"
}

@test "[heavy] menu creates an azd environment and fails closed on discovery or save errors" {
  setup_target_menu
  printf '%s\n' 'Select Azure targets' '11111111-1111-1111-1111-111111111111' \
    'group:rg-team' 'new' 'Exit' >"$MENU_CHOICES"
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
  jq -e '.selected=="dev" and any(.environments[]; .Name=="dev")' "$MENU_STATE"
  local failure
  for failure in subscriptions groups environments save; do
    export AZURE_MENU_FAIL=$failure
    : >"$TOOL_LOG"
    case "$failure" in
      subscriptions) printf '%s\n' 'Select Azure targets' 'Exit' >"$MENU_CHOICES" ;;
      groups) printf '%s\n' 'Select Azure targets' '11111111-1111-1111-1111-111111111111' 'Exit' >"$MENU_CHOICES" ;;
      environments) printf '%s\n' 'Select Azure targets' '11111111-1111-1111-1111-111111111111' 'group:rg-team' 'Exit' >"$MENU_CHOICES" ;;
      save) printf '%s\n' 'Select Azure targets' '11111111-1111-1111-1111-111111111111' 'group:rg-team' 'environment:fixture' 'Exit' >"$MENU_CHOICES" ;;
    esac
    run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
    [ "$status" -eq 0 ]
    [[ "$output" == *'Error:'* && "$output" != *'Azure targets saved.'* ]]
    ! grep -q 'env select' "$TOOL_LOG"
    if [[ "$failure" != save ]]; then ! grep -Eq 'account set|env (set|new)' "$TOOL_LOG"; fi
  done
}

@test "tenant-specific UI logins use persistent native cache locations across CLI sessions" {
  setup_target_menu
  export MENU_INPUT=tenant.example OFFER_TARGETS=true
  printf '%s\n' 'Sign in to Azure' 'Both tools (recommended)' 'Device code' \
    '11111111-1111-1111-1111-111111111111' 'group:rg-team' 'environment:fixture' 'Exit' >"$MENU_CHOICES"
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
  [ -f "$AZURE_CONFIG_DIR/test-login" ]
  [ -f "$AZD_CONFIG_DIR/test-login" ]
  grep -qx 'az login --use-device-code --tenant tenant.example' "$TOOL_LOG"
  grep -qx 'azd auth login --use-device-code --tenant-id tenant.example' "$TOOL_LOG"
  jq -e '.selected=="fixture" and .targets.AZURE_TENANT_ID=="22222222-2222-2222-2222-222222222222"' "$MENU_STATE"
  : >"$TOOL_LOG"
  printf '%s\n' 'Select Azure targets' '11111111-1111-1111-1111-111111111111' \
    'group:rg-team' 'environment:fixture' 'Exit' >"$MENU_CHOICES"
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" ui --no-progress' /dev/null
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
    printf '%s\n' 'Select Azure targets' 'Exit' >"$MENU_CHOICES"
    run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
    [ "$status" -eq 0 ]
    [[ "$output" == *'Error: no unambiguous enabled subscriptions'* && "$output" != *'Azure targets saved.'* ]]
    ! grep -Eq 'account set|env (new|set|select)|group list' "$TOOL_LOG"
  done
  unset MENU_SUBSCRIPTIONS
  export MENU_GROUPS='{}'
  printf '%s\n' 'Select Azure targets' '11111111-1111-1111-1111-111111111111' 'Exit' >"$MENU_CHOICES"
  : >"$TOOL_LOG"
  run env TERM=xterm-256color timeout 30 script -qec 'stty cols 100 rows 30; "$CLI" menu --no-progress' /dev/null
  [ "$status" -eq 0 ]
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
  [[ "$output" == *'Checking tools'* ]]
  mkdir "$BATS_TEST_TMPDIR/runtime"
  export TMPDIR="$BATS_TEST_TMPDIR/runtime" TOOL_DELAY=5 CANCEL_PIDFILE="$BATS_TEST_TMPDIR/child.pid"
  run bash -c '{ sleep 0.4; printf "\003"; } | TERM=xterm-256color timeout 4 script -qec '\''stty cols 80 rows 30; "$CLI" diagnose'\'' /dev/null'
  [ "$status" -eq 130 ]
  [ -z "$(find "$TMPDIR" -mindepth 1 -print -quit)" ]
  [ -f "$CANCEL_PIDFILE" ]
  child=$(cat "$CANCEL_PIDFILE")
  ! kill -0 "$child" 2>/dev/null
}
