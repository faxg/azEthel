#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
python="${AZETHEL_PYTHON:?AZETHEL_PYTHON must select the container interpreter}"
venv="$(dirname -- "$(dirname -- "$python")")"

python3.12 -m venv "$venv"
"$python" -m pip install --requirement "$root/requirements.lock" --editable "$root"
"$python" -m pip check
"$root/azethel" --help >/dev/null
