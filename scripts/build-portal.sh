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
  revision=$(jq -er '.variables.sourceRevision | strings | select(test("^[a-f0-9]{40}$"))' "$destination")
else
  revision=$(git -C "$root" rev-parse HEAD)
fi
sources=$(git -C "$root" show "$revision:config/sources.json" | jq -ce 'map({name, url, ref, commit})')
az bicep build --file "$root/infra/portal/main.bicep" --stdout |
  jq --arg revision "$revision" --argjson sources "$sources" \
    --rawfile regions "$root/config/eu-data-boundary-regions.txt" \
    --slurpfile settings "$root/config/settings.json" '
    ($regions | split("\n") | map(gsub("\r$"; "")) | map(select(length > 0 and (startswith("#") | not)))) as $regions |
    def regionDefaults($region):
      if ($regions | index($region)) != null then {defaultValue: $region, allowedValues: $regions}
      else error("Portal region default is outside the shared region policy: \($region)") end;
    .parameters.applicationRegion += regionDefaults($settings[0].data.DEFAULT_AZURE_LOCATION) |
    .parameters.aiRegion += regionDefaults($settings[0].data.DEFAULT_AZURE_AI_LOCATION) |
    .variables.sourceRevision = $revision |
    .metadata.workloadSources = $sources |
    .parameters.deploymentConsent.metadata.description +=
      (" Pinned GitLab tags: " + ($sources | map(.ref | ltrimstr("refs/tags/")) | join(", ")) + ".")
  ' >"$temporary"
if [[ "$mode" == --check ]]; then
  cmp --silent "$temporary" "$destination" || {
    printf '%s\n' 'Portal ARM template is stale. Run bash scripts/build-portal.sh and commit the generated template.' >&2
    exit 1
  }
else
  cp "$temporary" "$destination"
fi
