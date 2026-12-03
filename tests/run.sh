#!/usr/bin/env bash
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
for tool in bash gum jq timeout shellcheck bats script; do
  command -v "$tool" >/dev/null || { printf 'Missing test dependency: %s\n' "$tool" >&2; exit 127; }
done
mapfile -t scripts < <(find scripts .devcontainer -type f -name '*.sh' -print | sort)
for script_file in "${scripts[@]}"; do bash -n "$script_file"; done
# Analyze sourced modules together so their shared state is checked in context.
shellcheck -x azethel tests/run.sh .devcontainer/setup.sh
bats tests/*.bats
