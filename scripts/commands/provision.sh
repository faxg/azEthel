#!/usr/bin/env bash
# Shared CLI state is supplied by the dispatcher.
# shellcheck disable=SC2154

provision_run() {
  local seconds=$1 title=$2 stream
  shift 2
  printf '%s\n' "$title"
  if ! RUN_TITLE="$title" run_capture "$work/provision.out" "$seconds" "$@"; then
    # Do not replay other calls: their output can contain credentials.
    if [[ "$1" == azd && "${2:-}" == provision && ( -s "$work/provision.out" || -s "$work/command.err" ) ]]; then
      printf 'azd provision diagnostics (stdout, then stderr):\n' >&2
      for stream in "$work/provision.out" "$work/command.err"; do
        [[ -s "$stream" ]] || continue
        cat -- "$stream" >&2
        printf '\n' >&2
      done
      RUN_ERROR=${RUN_ERROR/; run it directly for details./.}
    fi
    die 1 "$title failed: $RUN_ERROR No further lifecycle steps were attempted; inspect the native tool and retry ./azethel $command_name."
  fi
}

provision_set() {
  provision_run 30 "Saving $1 in the selected azd environment" azd env set "$1" "$2"
}

provision_context() {
  local tool
  for tool in az azd; do require "$tool"; done
  cd "$root"
  settings_load
  [[ -z "$SETTINGS_ERROR" ]] || die 1 "$SETTINGS_ERROR"
  [[ -n "${env_values[AZURE_ENV_NAME]:-}" ]] || die 2 "Select an azd environment first: azd env new <name> or azd env select <name>."
  [[ -n "${env_values[AZURE_RESOURCE_GROUP]:-}" ]] ||
    die 2 "Set AZURE_RESOURCE_GROUP in the selected azd environment first."
  provision_run 30 "Verifying the selected Azure context" az account show --output json --only-show-errors
  jq -e -L "$root/scripts/filters" \
    --arg subscription "${env_values[AZURE_SUBSCRIPTION_ID]-}" --arg tenant "${env_values[AZURE_TENANT_ID]-}" '
    include "checks"; azure_context($subscription; $tenant) | all(.checks[]; .status == "PASS")' \
    "$work/provision.out" >/dev/null ||
    die 2 "Select matching AZURE_SUBSCRIPTION_ID and AZURE_TENANT_ID in azd and the active Azure CLI context; run diagnose --check-azure."
}

provision_validate() {
  local postgres=$1 password='{"value":""}'
  if [[ "$postgres" == true ]]; then
    password='{"value":"PreviewOnly123!NotARealPassword"}'
  fi
  jq -n --arg name "${env_values[AZURE_ENV_NAME]}" \
    --arg location "${settings[AZURE_LOCATION]}" --arg aks "${settings[AKS_KUBERNETES_VERSION]}" \
    --arg version "${settings[POSTGRES_VERSION]}" --arg sku "${settings[POSTGRES_SKU_NAME]}" \
    --arg tier "${settings[POSTGRES_SKU_TIER]}" --arg pg "$postgres" --argjson password "$password" \
    '{parameters:{environmentName:{value:$name}, location:{value:$location},
      kubernetesVersion:{value:$aks}, postgresVersion:{value:$version},
      postgresSkuName:{value:$sku}, postgresSkuTier:{value:$tier},
      provisionPostgres:{value:$pg}, postgresAdminPassword:$password}}' >"$work/validation-parameters.json"
  provision_run 180 "Validating infrastructure parameters and Azure deployment permissions (PostgreSQL: $postgres)" \
    az deployment group validate --subscription "${env_values[AZURE_SUBSCRIPTION_ID]}" \
    --resource-group "${env_values[AZURE_RESOURCE_GROUP]}" --template-file "$work/provision-template.json" \
    --parameters "@$work/validation-parameters.json" --validation-level Provider --output json --only-show-errors
  jq -e 'type == "object" and .error == null and .properties.error == null and
    .properties.provisioningState == "Succeeded"' "$work/provision.out" >/dev/null ||
    die 1 "Azure did not return a successful infrastructure validation; no further steps were attempted."
}

provision_deployed() {
  local module key id
  local -a modules=(network shared identities aks) keys=()
  [[ "$skip_postgres" == true ]] || modules+=(postgres)
  for module in "${modules[@]}"; do
    provision_run 60 "Checking the completed $module deployment" \
      az deployment group show --name "$module" --subscription "${env_values[AZURE_SUBSCRIPTION_ID]}" \
      --resource-group "${env_values[AZURE_RESOURCE_GROUP]}" --output json --only-show-errors
    jq -e '.properties.provisioningState == "Succeeded" and
      (.properties.outputs | type == "object")' "$work/provision.out" >/dev/null ||
      die 1 "The $module deployment has not succeeded; inspect its Azure deployment operations."
    cp "$work/provision.out" "$work/deployed-module.json"
    case "$module" in
      network) keys=(vnetId postgresDnsZoneId postgresDnsLinkId) ;;
      shared) keys=(registryId vaultId storageId workspaceId) ;;
      identities) keys=(clusterIdentityId kubeletIdentityId runtimeIdentityId bootstrapIdentityId) ;;
      aks) keys=(clusterId) ;;
      postgres) keys=(serverId bootstrapAdministratorId) ;;
    esac
    for key in "${keys[@]}"; do
      id=$(jq -er --arg key "$key" '.properties.outputs[$key].value |
        strings | select(startswith("/subscriptions/"))' "$work/deployed-module.json") ||
        die 1 "The $module deployment is missing the expected $key resource ID."
      provision_run 60 "Checking deployed resource $module/$key" \
        az resource show --ids "$id" --subscription "${env_values[AZURE_SUBSCRIPTION_ID]}" --output json --only-show-errors
      jq -e --arg id "$id" '(.id | ascii_downcase) == ($id | ascii_downcase) and
        (.properties.provisioningState == null or .properties.provisioningState == "Succeeded")' \
        "$work/provision.out" >/dev/null ||
        die 1 "The $module/$key resource is missing or not successfully provisioned."
    done
  done
  printf '%s\n' 'Deployed infrastructure resources exist and report no failed provisioning state. This is not application health or full configuration-drift validation.'
}

command_provision() {
  local key line region_ok=false reference vault subscription
  provision_context
  if [[ "$command_name" == validate && "$skip_postgres_set" == false && "${env_values[PROVISION_POSTGRES]-}" == false ]]; then
    skip_postgres=true
  fi
  # Reuse the preflight identity guard; az and azd authenticate independently.
  # shellcheck source=scripts/report.sh
  source "$root/scripts/report.sh"
  # shellcheck source=scripts/commands/diagnose.sh
  source "$root/scripts/commands/diagnose.sh"
  report_init
  diagnose_identity "${env_values[AZURE_SUBSCRIPTION_ID]}" "${env_values[AZURE_TENANT_ID]}" ||
    die 2 "Cannot verify matching Azure CLI and azd deployment identities. Sign in to both with the same account/tenant and run diagnose."
  reference=${env_values[POSTGRES_ADMIN_PASSWORD]-}
  if [[ "$command_name" == provision && "$skip_postgres" != true && -z "$reference" ]]; then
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
  subscription=${env_values[AZURE_SUBSCRIPTION_ID]}
  provision_run 20 "Checking the installed Bicep CLI" az bicep version
  [[ -s "$work/provision.out" ]] || die 1 "Install the Bicep CLI before provisioning."
  provision_run 60 "Compiling infrastructure before provisioning" \
    az bicep build --file "$root/infra/main.bicep" --stdout
  [[ -s "$work/provision.out" ]] || die 1 "Bicep compilation returned no template."
  cp "$work/provision.out" "$work/provision-template.json"
  if [[ "$skip_postgres" == true ]]; then
    # Omitted PostgreSQL settings must not block core-only validation.
    settings[POSTGRES_VERSION]=${setting_defaults[POSTGRES_VERSION]}
    settings[POSTGRES_SKU_NAME]=${setting_defaults[POSTGRES_SKU_NAME]}
    settings[POSTGRES_SKU_TIER]=${setting_defaults[POSTGRES_SKU_TIER]}
    provision_validate false
  else
    provision_validate true
  fi
  if [[ "$command_name" == validate ]]; then
    if [[ "$deployed" == true ]]; then provision_deployed; fi
    printf '%s\n' 'Infrastructure validation passed using current settings. No resources or azd settings were changed. PostgreSQL uses an inert placeholder; secret access, live capacity and deployed service health are not verified.'
    return
  fi

  if [[ "$yes" != true ]]; then
    [[ "$rich" == true && -t 0 ]] ||
      die 2 "Provision creates billable Azure resources but does not deploy applications. Review diagnose --check-azure and rerun with --yes to confirm."
    gum confirm 'Create billable infrastructure in the selected azd environment (applications are not deployed)?' || exit 130
  fi
  local -a keys=(AZURE_LOCATION AKS_KUBERNETES_VERSION)
  [[ $skip_postgres == true ]] || keys+=(POSTGRES_VERSION POSTGRES_SKU_NAME POSTGRES_SKU_TIER)
  export AZURE_SUBSCRIPTION_ID="$subscription" AZURE_TENANT_ID="${env_values[AZURE_TENANT_ID]}"
  export AZURE_ENV_NAME="${env_values[AZURE_ENV_NAME]}" AZURE_RESOURCE_GROUP="${env_values[AZURE_RESOURCE_GROUP]}"
  for key in "${keys[@]}"; do
    provision_set "$key" "${settings[$key]}"
    # azd loads environment variables before its .env; keep both sources aligned.
    export "$key=${settings[$key]}"
  done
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
  provision_deployed
  printf '%s\n' 'Infrastructure provisioning completed. Applications, bootstrap jobs, image builds and HTTPS rollout are not implemented; this is not a working application deployment.'
}

deprovision_purge_vaults() {
  local group=$1 subscription=$2 vault location protected blocked=false
  provision_run 60 "Listing soft-deleted Key Vaults in the selected subscription" \
    az keyvault list-deleted --resource-type vault --subscription "$subscription" --output json --only-show-errors
  jq -r --arg prefix "/subscriptions/$subscription/resourceGroups/$group/providers/Microsoft.KeyVault/vaults/" \
    --arg environment "${env_values[AZURE_ENV_NAME]}" '
    if type != "array" then error("expected a list of deleted vaults") else .[] end |
    select(.properties.tags.project == "azethel" and .properties.tags.environment == $environment) |
    select((.properties.vaultId | ascii_downcase) | startswith($prefix | ascii_downcase)) |
    if (.name | test("^[a-zA-Z][a-zA-Z0-9-]{1,22}[a-zA-Z0-9]$")) and
       (.properties.vaultId | ascii_downcase) == (($prefix + .name) | ascii_downcase) and
       (.properties.location | test("^[a-zA-Z0-9]+$")) and
       (.properties.purgeProtectionEnabled | type == "boolean")
    then [.name, .properties.location, .properties.purgeProtectionEnabled] | @tsv
    else error("invalid matching deleted vault metadata") end
  ' "$work/provision.out" >"$work/deleted-vaults.tsv" 2>/dev/null ||
    die 1 "Could not safely identify deleted Key Vaults; no vaults were purged."
  if [[ ! -s "$work/deleted-vaults.tsv" ]]; then
    printf '%s\n' 'No matching soft-deleted azEthel Key Vaults were found.'
    return
  fi
  while IFS=$'\t' read -r vault location protected; do
    if [[ "$protected" == true ]]; then
      printf 'Key Vault %s remains soft-deleted: Azure purge protection requires waiting for retention to expire.\n' "$vault" >&2
      blocked=true
      continue
    fi
    provision_run 300 "Permanently purging Key Vault $vault ($location)" \
      az keyvault purge --name "$vault" --location "$location" --subscription "$subscription" --output none --only-show-errors
    printf 'Purged Key Vault %s.\n' "$vault"
  done <"$work/deleted-vaults.tsv"
  [[ "$blocked" == false ]] || die 1 "Resource group removal completed, but protected Key Vaults could not be purged."
}

command_deprovision() {
  local key group subscription confirmation purge_warning='No purge.'
  provision_context
  group=${env_values[AZURE_RESOURCE_GROUP]}
  subscription=${env_values[AZURE_SUBSCRIPTION_ID]}
  printf 'Delete resource group %s in subscription %s, including ALL resources and data (also resources not created by azEthel).\n' "$group" "$subscription"
  if [[ "$purge" == true ]]; then
    purge_warning='Also permanently purge matching unprotected soft-deleted azEthel Key Vaults.'
    printf '%s\n' "$purge_warning"
  fi
  if [[ "$yes" != true ]]; then
    [[ -n "${AZETHEL_TUI_SOCKET:-}" || ( "$rich" == true && -t 0 ) ]] ||
      die 2 "Deprovision permanently deletes the selected resource group and its data. Rerun with --yes only after reviewing its contents."
    confirmation=$(ui_prompt input --header "Delete ALL resources/data in $group ($subscription)? Type the resource group name to confirm. $purge_warning" --value '') || exit 130
    [[ "$confirmation" == "$group" ]] || die 2 "Resource group confirmation did not match; nothing was deleted."
  fi
  provision_run 30 "Checking whether the selected resource group exists" \
    az group exists --name "$group" --subscription "$subscription" --output json --only-show-errors
  case "$(cat "$work/provision.out")" in
    true)
      provision_run 3600 "Deleting the selected resource group; Azure orders dependent resource removal" \
        az group delete --name "$group" --subscription "$subscription" --yes --only-show-errors
      provision_run 30 "Verifying resource group deletion" \
        az group exists --name "$group" --subscription "$subscription" --output json --only-show-errors
      [[ "$(cat "$work/provision.out")" == false ]] ||
        die 1 "Resource group deletion is not complete. Local deployment outputs were retained; inspect Azure before retrying." ;;
    false) ;;
    *) die 1 "Azure returned an invalid resource group existence response; nothing was deleted." ;;
  esac
  for key in AKS_CLUSTER_NAME AKS_CLUSTER_ID ACR_NAME ACR_LOGIN_SERVER KEY_VAULT_NAME KEY_VAULT_ID \
    STORAGE_ACCOUNT_NAME DOCUMENT_CONTAINER_NAME POSTGRES_SERVER_NAME POSTGRES_FQDN \
    RUNTIME_IDENTITY_CLIENT_ID BOOTSTRAP_IDENTITY_CLIENT_ID POSTGRES_ADMIN_PASSWORD PROVISION_POSTGRES; do
    provision_set "$key" ""
  done
  printf '%s\n' 'Resource group is absent. Environment, target selections and sizing settings were preserved; recreate/select an existing resource group before provisioning again. External resources and backups outside this group were not removed.'
  if [[ "$purge" == true ]]; then
    deprovision_purge_vaults "$group" "$subscription"
  else
    printf '%s\n' 'Soft-deleted resources were not purged and may prevent immediate name reuse.'
  fi
  printf '%s\n' 'Infrastructure deprovisioned.'
}
