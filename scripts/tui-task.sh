#!/usr/bin/env bash
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/runtime.sh
source "$root/scripts/runtime.sh"
# shellcheck source=scripts/cli.sh
source "$root/scripts/cli.sh"
# shellcheck source=scripts/ui.sh
source "$root/scripts/ui.sh"
# shellcheck source=scripts/settings.sh
source "$root/scripts/settings.sh"
# shellcheck source=scripts/commands/azure-setup.sh
source "$root/scripts/commands/azure-setup.sh"
task=${1:-}
shift
cli_parse menu
rich=false
case "$task" in
  targets) ui_azure_targets menu ;;
  locations) ui_azure_locations ;;
  login) ui_azure_login "$@" ;;
  settings)
    output=json
    require jq
    require timeout
    cd "$root"
    runtime_init
    settings_load
    [[ -z "$SETTINGS_ERROR" ]] || die 1 "$SETTINGS_ERROR"
    jq -n --arg environment "${env_values[AZURE_ENV_NAME]-}" \
      --arg group "${env_values[AZURE_RESOURCE_GROUP]-}" \
      --arg region "${settings[AZURE_LOCATION]}" --arg ai_region "${settings[AZURE_AI_LOCATION]}" \
      '{environment:$environment, group:$group, region:$region, ai_region:$ai_region}'
    ;;
  *) die 2 "Unknown interactive setup task." ;;
esac
