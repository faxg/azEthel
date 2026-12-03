#!/usr/bin/env bats
load test_helper
setup() { setup_cli; }

plain_terminal() {
  printf '%s' "$output" | jq -Rrs '
    gsub("\u001b\\[[0-?]*[ -/]*[@-~]"; "") |
    gsub("\u001b\\][^\u0007\u001b]*(\u0007|\u001b\\\\)"; "") | gsub("\r"; "")'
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
  [[ "$plain" == *'Next steps'*'application region'*'Help links'* ]]
  run env NO_COLOR=1 TERM=xterm-256color script -qec 'stty cols 80 rows 30; "$CLI" diagnose --no-progress' /dev/null
  [ "$status" -eq 1 ]
  ! printf '%s' "$output" | grep -qE $'\033\\[[0-9;]*(38|48|91|92|93)[;m:]'
}

@test "[heavy] real Gum renders menu selection once and skips empty report sections" {
  export REAL_GUM
  REAL_GUM=$(command -v gum)
  cat >"$TOOLS/gum" <<'STUB'
#!/usr/bin/env bash
if [[ "$1" == choose ]]; then printf 'Check readiness\n'; else exec "$REAL_GUM" "$@"; fi
STUB
  chmod +x "$TOOLS/gum"
  run env TERM=xterm-256color script -qec 'stty cols 80 rows 30; "$CLI" ui --no-progress' /dev/null
  [ "$status" -eq 1 ]
  plain=$(plain_terminal)
  [ "$(printf '%s' "$plain" | grep -c '_____ _   _')" -eq 1 ]
  [[ "$plain" == *'Ethel on Azure / command line tools'* && "$plain" == *'Readiness checks'* ]]
  [[ "$plain" != *'no input provided'* ]]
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
