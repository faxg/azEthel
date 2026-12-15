#!/usr/bin/env bats
load test_helper
setup() {
  setup_cli
  SOURCE="$BATS_TEST_TMPDIR/source"
  git init --quiet --initial-branch=main "$SOURCE"
  printf 'FROM scratch\n' >"$SOURCE/Dockerfile"
  git -C "$SOURCE" add Dockerfile
  git -C "$SOURCE" -c user.name=Fixture -c user.email=fixture@example.invalid commit --quiet -m fixture
  git -C "$SOURCE" -c user.name=Fixture -c user.email=fixture@example.invalid tag -am release release
  COMMIT=$(git -C "$SOURCE" rev-parse HEAD)
  jq -n --arg url "file://$SOURCE" --arg commit "$COMMIT" '
    [{name:"ethelapp",url:$url,ref:"refs/tags/release",commit:$commit,
      files:["Dockerfile"],markers:{"Dockerfile":["FROM scratch"]}}] |
    . + [.[0] + {name:"ethelflow"}]' >"$TEST_ROOT/config/sources.json"
}

@test "refs verifies annotated tags and full SHAs without checking out files" {
  run "$CLI" refs --app-ref "${COMMIT^^}" --output json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e --arg commit "$COMMIT" '.ready and all(.checks[]; .status == "PASS" and .detail == $commit)'
  run "$CLI" refs
  [ "$status" -eq 0 ]
  [[ "$output" == *PASS*ethelapp*PASS*ethelflow* && "$output" != *"$COMMIT"* ]]
  run "$CLI" refs --verbose
  [ "$status" -eq 0 ]
  [[ "$output" == *"$COMMIT"* ]]
  [ ! -e "$TOOL_LOG" ]
}

@test "refs emits named progress without changing JSON output" {
  run --separate-stderr env AZETHEL_TUI_SOCKET=fixture "$CLI" refs --output json
  [ "$status" -eq 0 ]
  jq -e '.ready and all(.checks[]; .status == "PASS")' <<<"$output"
  [[ "$stderr" == *$'AZETHEL_PROGRESS\tChecking ethelapp source'* &&
     "$stderr" == *$'AZETHEL_PROGRESS\tChecking ethelflow source'* ]]
}

@test "ambiguous and hostile refs fail without hiding the other source" {
  git -C "$SOURCE" branch release
  run "$CLI" refs --app-ref release --output json
  [ "$status" -eq 1 ]
  printf '%s' "$output" | jq -e '.checks[0].status == "FAIL" and .checks[1].status == "PASS"'
  run "$CLI" refs --app-ref '--upload-pack=bad' --output json
  [ "$status" -eq 1 ]
  [[ "$output" == *'Use a branch'* ]]
  run "$CLI" refs --app-ref '$(touch injected)' --output json
  [ "$status" -eq 1 ]
  [ ! -e injected ]
}

@test "moved pins and missing build contracts remain failures" {
  jq '.[0].commit = "0000000000000000000000000000000000000000" |
    .[1].markers.Dockerfile = ["MISSING"]' "$TEST_ROOT/config/sources.json" >"$TEST_ROOT/config/new.json"
  mv "$TEST_ROOT/config/new.json" "$TEST_ROOT/config/sources.json"
  run "$CLI" refs --output json
  [ "$status" -eq 1 ]
  printf '%s' "$output" | jq -e 'all(.checks[]; .status == "FAIL")'
  [[ "$output" == *'expected pin'* && "$output" == *'build contract'* ]]
}
