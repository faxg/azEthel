#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
gum --version
jq --version
bash "$root/tests/run.sh"
"$root/azethel" --help >/dev/null
"$root/azethel" version --output json >/dev/null
