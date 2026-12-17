#!/usr/bin/env bash
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

mode=fast
files=()
for arg in "$@"; do
  case "$arg" in
    --help|-h)
      printf '%s\n' 'Usage: bash tests/run.sh [--all | --heavy] [tests/*.bats ...]' \
        'Default: lint and run fast tests. --all includes heavy tests; --heavy runs only heavy tests.' \
        'Optional .bats paths (relative to the repo root) narrow the selected suite.'
      exit 0 ;;
    --all|--heavy)
      if [[ "$mode" != fast && "$mode" != "${arg#--}" ]]; then
        printf 'Choose either --all or --heavy, not both.\n' >&2
        exit 2
      fi
      mode=${arg#--} ;;
    -*)
      printf 'Unknown option: %s. See bash tests/run.sh --help.\n' "$arg" >&2
      exit 2 ;;
    *.bats)
      if [[ ! -f "$arg" ]]; then
        printf 'Test file not found: %s\n' "$arg" >&2
        exit 2
      fi
      files+=("$arg") ;;
    *)
      printf 'Expected a .bats file, got: %s\n' "$arg" >&2
      exit 2 ;;
  esac
done
if (( ${#files[@]} == 0 )); then files=(tests/*.bats); fi

run_bootstrap_tests=false
for test_file in "${files[@]}"; do
  if [[ "$test_file" == tests/deploy.bats || "$test_file" == ./tests/deploy.bats ]]; then
    run_bootstrap_tests=true
    break
  fi
done
for tool in bash gum jq timeout shellcheck bats script envsubst; do
  command -v "$tool" >/dev/null || { printf 'Missing test dependency: %s\n' "$tool" >&2; exit 127; }
done
if [[ "$run_bootstrap_tests" == true ]]; then
  command -v python3 >/dev/null || { printf 'Missing test dependency: python3\n' >&2; exit 127; }
fi
mapfile -t scripts < <(find scripts .devcontainer -type f -name '*.sh' -print | sort)
for script_file in "${scripts[@]}"; do bash -n "$script_file"; done
# Analyze sourced modules together so their shared state is checked in context.
shellcheck -x azethel tests/run.sh .devcontainer/setup.sh scripts/tui-task.sh scripts/build-tui.sh \
  scripts/build-portal.sh scripts/portal-prerequisites.sh scripts/portal-deploy.sh scripts/render-foundry-runtime.sh
if [[ "$run_bootstrap_tests" == true ]]; then
  python3 -B -c 'import pathlib, sys; [compile(pathlib.Path(p).read_text(encoding="utf-8"), p, "exec") for p in sys.argv[1:]]' \
    scripts/bootstrap-databases.py scripts/verify-schema.py scripts/smoke-workload.py
  python3 -B tests/bootstrap_databases_test.py
fi
for test_file in "${files[@]}"; do
  if [[ "$test_file" == tests/terminal.bats || "$test_file" == ./tests/terminal.bats ]]; then
    command -v go >/dev/null || { printf 'Missing test dependency: Go 1.26+\n' >&2; exit 127; }
    go test ./cmd/azethel-ui
    bash scripts/build-tui.sh
    break
  fi
done
case "$mode" in
  fast)
    printf '%s\n' 'Running fast tests (heavy cases excluded).'
    bats --filter '^[^[]' "${files[@]}" ;;
  heavy) bats --filter '^\[heavy\] ' "${files[@]}" ;;
  all) bats "${files[@]}" ;;
esac
