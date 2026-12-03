#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
go -C "$root" mod download
go -C "$root" mod verify
go -C "$root" test ./...
go -C "$root" build -o "$root/.build/azethel" ./cmd/azethel
"$root/.build/azethel" --help >/dev/null
