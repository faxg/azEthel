#!/usr/bin/env bash
# Shared CLI state is supplied by the dispatcher.
# shellcheck disable=SC2154

provision_run() {
  local seconds=$1 title=$2
  shift 2
  printf '%s\n' "$title"
  if ! RUN_TITLE="$title" run_capture "$work/provision.out" "$seconds" "$@"; then
    die 1 "$title failed: $RUN_ERROR No further provisioning was attempted; fix the error and rerun ./azethel provision."
  fi
}

provision_set() {
  provision_run 30 "Saving $1 in the selected azd environment" azd env set "$1" "$2"
}

command_provision() {
  local tool key line region_ok=false reference vault subscription
  for tool in az azd; do require "$tool"; done
  cd "$root"
  settings_load
  [[ -z "$SETTINGS_ERROR" ]] || die 1 "$SETTINGS_ERROR"
  [[ -n "${env_values[AZURE_ENV_NAME]:-}" ]] || die 2 "Select an azd environment first: azd env new <name> or azd env select <name>."
  [[ -n "${env_values[AZURE_RESOURCE_GROUP]:-}" ]] ||
    die 2 "Set AZURE_RESOURCE_GROUP to an existing resource group in the selected azd environment before provisioning."
  reference=${env_values[POSTGRES_ADMIN_PASSWORD]-}
  if [[ "$skip_postgres" != true && -z "$reference" ]]; then
    require openssl
    require tr
  fi
  if [[ -n "$reference" ]] && ! jq -en --rawfile value <(printf '%s' "$reference") \
    '$value | test("^akvs://[0-9a-fA-F-]{36}/[a-zA-Z0-9-]{3,24}/[a-zA-Z0-9-]+$")' >/dev/null; then
    die 2 "POSTGRES_ADMIN_PASSWORD must be a Key Vault reference, not plaintext. Remove the local value before provisioning."
  fi
  [[ -r "$root/config/eu-data-boundary-regions.txt" ]] || die 1 "Cannot read the EU region policy."
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" != "${settings[AZURE_LOCATION]}" || -z "$line" || "$line" == \#* ]] || region_ok=true
  done <"$root/config/eu-data-boundary-regions.txt"
  [[ "$region_ok" == true ]] || die 2 "Select a permitted EU application region with --location."
  jq -n -L "$root/scripts/filters" \
    --arg aks "${settings[AKS_KUBERNETES_VERSION]}" --arg pg_version "${settings[POSTGRES_VERSION]}" \
    --arg pg_sku "${settings[POSTGRES_SKU_NAME]}" --arg pg_tier "${settings[POSTGRES_SKU_TIER]}" \
    --arg skip "$skip_postgres" '
    include "checks";
    {aks:$aks, pg_version:$pg_version, pg_sku:$pg_sku, pg_tier:$pg_tier, ai_mode:"managed", phase:"false", secret:""} |
    [configuration_checks | select(.name != "AI model compatibility") |
      select($skip != "true" or (.name | startswith("PostgreSQL") | not))] |
    all(.[]; .status == "PASS")' >"$work/provision-valid.json"
  jq -e '. == true' "$work/provision-valid.json" >/dev/null ||
    die 2 "Invalid infrastructure settings; run ./azethel diagnose and correct version/SKU/tier selections."
  provision_run 30 "Verifying the selected Azure context" az account show --output json --only-show-errors
  jq -e -L "$root/scripts/filters" \
    --arg subscription "${env_values[AZURE_SUBSCRIPTION_ID]-}" --arg tenant "${env_values[AZURE_TENANT_ID]-}" '
    include "checks"; azure_context($subscription; $tenant) | all(.checks[]; .status == "PASS")' \
    "$work/provision.out" >/dev/null ||
    die 2 "Select matching AZURE_SUBSCRIPTION_ID and AZURE_TENANT_ID in azd and the active Azure CLI context; run diagnose --check-azure."
  subscription=${env_values[AZURE_SUBSCRIPTION_ID]}
  provision_run 20 "Checking the installed Bicep CLI" az bicep version
  [[ -s "$work/provision.out" ]] || die 1 "Install the Bicep CLI before provisioning."
  provision_run 60 "Compiling infrastructure before provisioning" \
    az bicep build --file "$root/infra/main.bicep" --stdout
  [[ -s "$work/provision.out" ]] || die 1 "Bicep compilation returned no template."

  if [[ "$yes" != true ]]; then
    [[ "$rich" == true && -t 0 ]] ||
      die 2 "Provision creates billable Azure resources but does not deploy applications. Review diagnose --check-azure and rerun with --yes to confirm."
    gum confirm 'Create billable infrastructure in the selected azd environment (applications are not deployed)?' || exit 130
  fi
  local -a keys=(AZURE_LOCATION AKS_KUBERNETES_VERSION)
  [[ $skip_postgres == true ]] || keys+=(POSTGRES_VERSION POSTGRES_SKU_NAME POSTGRES_SKU_TIER)
  for key in "${keys[@]}"; do
    provision_set "$key" "${settings[$key]}"
    # azd loads environment variables before its .env; keep both sources aligned.
    export "$key=${settings[$key]}"
  done
  export AZURE_SUBSCRIPTION_ID="$subscription" AZURE_TENANT_ID="${env_values[AZURE_TENANT_ID]}"
  if [[ "$skip_postgres" == true ]]; then
    provision_set PROVISION_POSTGRES false
    export PROVISION_POSTGRES=false POSTGRES_ADMIN_PASSWORD=''
    export POSTGRES_VERSION="${setting_defaults[POSTGRES_VERSION]}" POSTGRES_SKU_NAME="${setting_defaults[POSTGRES_SKU_NAME]}"
    export POSTGRES_SKU_TIER="${setting_defaults[POSTGRES_SKU_TIER]}"
    provision_run 3600 "Provisioning infrastructure without PostgreSQL" azd provision --no-prompt
  else
    if [[ -z "$reference" ]]; then
      vault=${env_values[KEY_VAULT_NAME]-}
      if [[ -z "$vault" ]]; then
        provision_set PROVISION_POSTGRES false
        provision_set POSTGRES_ADMIN_PASSWORD ""
        export PROVISION_POSTGRES=false POSTGRES_ADMIN_PASSWORD=''
        provision_run 3600 "Provisioning PostgreSQL dependencies" azd provision --no-prompt
        provision_run 30 "Reading the provisioned Key Vault name" azd env get-value KEY_VAULT_NAME
        vault=$(cat "$work/provision.out")
      fi
      [[ "$vault" =~ ^[a-zA-Z][a-zA-Z0-9-]{1,22}[a-zA-Z0-9]$ ]] ||
        die 1 "The selected environment has no valid KEY_VAULT_NAME after dependency provisioning."
      # List metadata only: a denied request must never be treated as an absent secret.
      if ! run_capture "$work/provision-secrets.json" 60 az keyvault secret list \
        --subscription "$subscription" --vault-name "$vault" --output json --only-show-errors; then
        die 1 "Cannot list Key Vault secret metadata. Ask an administrator to grant the provisioning identity Key Vault Secrets Officer on this vault (identify it with azd env get-value KEY_VAULT_NAME), then rerun; no password was generated or replaced."
      fi
      jq -e 'type == "array" and all(.[]; (.name | type == "string") and (.attributes.enabled | type == "boolean"))' \
        "$work/provision-secrets.json" >/dev/null || die 1 "Invalid Key Vault secret metadata; no password was generated or replaced."
      if jq -e 'any(.[]; .name == "postgres-admin-password")' "$work/provision-secrets.json" >/dev/null; then
        jq -e '[.[] | select(.name == "postgres-admin-password")] | length == 1 and .[0].attributes.enabled == true' \
          "$work/provision-secrets.json" >/dev/null ||
          die 1 "The existing PostgreSQL secret is disabled or ambiguous; inspect Key Vault before retrying. It was not replaced."
      else
        # The random value is never a shell variable, argument, environment value or log.
        if ! { printf 'Az9!'; openssl rand -base64 48; } | tr -d '\n' >"$work/postgres-password"; then
          die 1 "Could not generate the PostgreSQL credential; no secret was stored."
        fi
        chmod 600 "$work/postgres-password"
        provision_run 60 "Storing a generated PostgreSQL administrator secret in Key Vault" \
          az keyvault secret set --subscription "$subscription" --vault-name "$vault" \
          --name postgres-admin-password --file "$work/postgres-password" --output none --only-show-errors
        rm -- "$work/postgres-password"
      fi
      reference="akvs://$subscription/$vault/postgres-admin-password"
    fi
    provision_set POSTGRES_ADMIN_PASSWORD "$reference"
    export POSTGRES_ADMIN_PASSWORD="$reference"
    provision_set PROVISION_POSTGRES true
    export PROVISION_POSTGRES=true
    provision_run 3600 "Provisioning infrastructure including PostgreSQL" azd provision --no-prompt
  fi
  printf '%s\n' 'Infrastructure provisioning completed. Applications, bootstrap jobs, image builds and HTTPS rollout are not implemented; this is not a working application deployment.'
}
