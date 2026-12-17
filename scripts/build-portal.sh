#!/usr/bin/env bash
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
destination="$root/infra/portal/azuredeploy.json"
mode=${1:-build}
[[ $# -le 1 && ( "$mode" == build || "$mode" == --check ) ]] || {
  printf '%s\n' 'Usage: bash scripts/build-portal.sh [--check]' >&2
  exit 2
}
temporary=$(mktemp)
trap 'rm -f -- "$temporary"' EXIT
if [[ "$mode" == --check ]]; then
  revision=$(jq -er '.parameters.sourceRevision.defaultValue | select(test("^[a-f0-9]{40}$"))' "$destination")
else
  revision=$(git -C "$root" rev-parse HEAD)
fi
az bicep build --file "$root/infra/portal/main.bicep" --stdout |
  jq --arg revision "$revision" --rawfile regions "$root/config/eu-data-boundary-regions.txt" \
    --slurpfile settings "$root/config/settings.json" '
    ($regions | split("\n") | map(gsub("\r$"; "")) | map(select(length > 0 and (startswith("#") | not)))) as $regions |
    .parameters |= with_entries(
      if .value.metadata.sharedDefault? then
        .value.defaultValue = ($settings[0].data[.value.metadata.sharedDefault] // error("Missing shared default")) |
        (if .value.type == "int" then .value.defaultValue |= tonumber else . end) |
        del(.value.metadata.sharedDefault)
      else . end
    ) |
    .parameters.location.allowedValues = $regions |
    .parameters.aiLocation.allowedValues = $regions |
    .parameters.sourceRevision.defaultValue = $revision |
    .parameters.sourceRevision.allowedValues = [$revision]
  ' >"$temporary"
if [[ "$mode" == --check ]]; then
  cmp --silent "$temporary" "$destination" || {
    printf '%s\n' 'Portal ARM template is stale. Run bash scripts/build-portal.sh and commit the generated template.' >&2
    exit 1
  }
else
  cp "$temporary" "$destination"
fi
