#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
gum --version
jq --version
shellcheck "$root/azethel" "$root/scripts/completion.sh" "$root/.devcontainer/setup.sh"
go -C "$root" mod download
go -C "$root" mod verify
go -C "$root" test ./...
go -C "$root" build -o "$root/.build/azethel-core" ./cmd/azethel-core
"$root/azethel" --help >/dev/null
"$root/azethel" version --output json >/dev/null
