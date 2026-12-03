#!/usr/bin/env bash
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
command -v go >/dev/null 2>&1 || { printf 'Error: install Go 1.26+ to build the terminal UI.\n' >&2; exit 127; }
cd "$root"
mkdir -p .build
go build -trimpath -o .build/azethel-ui ./cmd/azethel-ui
