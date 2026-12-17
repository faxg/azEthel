#!/usr/bin/env bash

usage() {
  if [[ "${rich:-false}" == false ]]; then printf 'azEthel %s\n\n' "$cli_version"; fi
  cat <<'HELP'
## Usage
    ./azethel [command] [options]

## Commands
    diagnose       Check prerequisites for infrastructure provisioning (read-only)
    refs           Fetch and verify App and Flow source refs
    estimate       Look up an approximate, partial monthly Azure retail estimate
    create-or-use  Create or reuse a named resource group and save it as the azd target
    provision      Provision infrastructure and manage access prerequisites internally
    validate       Validate Bicep/current settings against Azure without deploying
    deploy         Deploy the App and Flow workloads to the saved AKS target
    deprovision    Delete the selected resource group and ALL its resources/data
    menu, ui       Open the full-screen guided terminal UI (requires a UI build)
    az / azd       Run the installed Azure tool unchanged (raw passthrough)
    version        Show CLI version information
    completion     Generate bash, zsh, fish or powershell completion

## Global options
    -h, --help            Show help without running checks
    -o, --output FORMAT   text (default); json for reports and version
    --no-color            Disable color; also honors NO_COLOR
    --no-progress         Disable Gum animation
    --verbose             Show detailed progress, reports, and managed change summaries

Diagnose never looks up prices; use estimate explicitly.
Raw az/azd commands can change or delete resources; no deployment gates apply.
HELP
  case "$command_name" in
    diagnose|estimate|provision|validate)
      if [[ "$command_name" == provision ]]; then
        printf '\n## Settings (options > shell > saved azd > defaults; provision saves effective settings)\n'
      else printf '\n## Settings (options > shell > saved azd > defaults)\n'; fi
      cat <<'HELP'
    Repository defaults and node sizing: config/settings.json
    --location REGION               Application region
    --postgres-sku-name SKU         PostgreSQL compute SKU
    --postgres-sku-tier TIER        PostgreSQL compute tier
HELP
      if [[ "$command_name" == provision || "$command_name" == validate ]]; then
        printf '    --ai-location REGION            Independent Foundry/model region\n'
        cat <<'HELP'
    --kubernetes-version VERSION    AKS Kubernetes version
    --postgres-version VERSION      PostgreSQL major version
    --skip-postgres                 Omit PostgreSQL (does not delete an existing server)

Select an azd environment and matching subscription/tenant first.
HELP
        if [[ "$command_name" == provision ]]; then
          printf '    --create-resource-group         Reuse the saved group; create rg-<prefix>-<unique> for a new lifetime\n'
          printf '    --project-prefix PREFIX         Prefix for a new lifetime only (default: ethel; existing targets unchanged)\n'
          printf '    --yes                           Confirm provisioning, including Foundry role changes and any needed preview/Key Vault changes\n'
          printf '    --fix-key-vault-access=false    Disable automatic Key Vault RBAC repair for the deployer\n'
          printf '    --fix-key-vault-access          Also allow repair on a legacy access-policy vault\n'
          printf '    --skip-foundry-user-role        Do not create the grant; preserve any existing assignment\n'
          printf '    --remove-foundry-user-role      Remove the deployer project-scoped Foundry User assignment\n'
          printf '\nWithout --create-resource-group, provision requires an existing selected resource group.\n'
          printf '\nProvision saves settings, validates and deploys Foundry, models, private DNS/endpoint, AKS and optional PostgreSQL. By default, it grants the deployer Foundry User on the project and syncs the account key to Key Vault; application workloads are not deployed. --remove-foundry-user-role requires confirmation (or --yes).\n'
        else
          printf '    --deployed                      Also check deployed resource existence/provisioning state\n\nValidation requires an existing group and changes no Azure resources. In a terminal, missing targets can be selected and saved with confirmation. Secret access and application health are not checked.\n'
        fi
      elif [[ "$command_name" == diagnose ]]; then
        cat <<'HELP'
    --ai-location REGION            Independent Foundry/model region
    --kubernetes-version VERSION    AKS Kubernetes version
    --postgres-version VERSION      PostgreSQL major version
    --ai-mode MODE                  Report an AI mode override (provision supports managed only)
    --skip-postgres                 Check prerequisites without PostgreSQL
    --check-refs                    Compatibility flag; source verification always runs
    --check-azure                   Compatibility flag; Azure checks run when applicable
    --managed-domain                Also inspect managed domain preview registration
HELP
      fi
      if [[ "$command_name" != estimate ]]; then
        printf '\nAKS_CLUSTER_ADMIN_PRINCIPAL_ID overrides the default AKS admin (deployer). Set an Entra object ID in azd, or in the process if not saved.\n'
      fi ;;
    create-or-use)
      cat <<'HELP'

    ./azethel create-or-use <resource-group> [--location REGION] [--yes]

    --location REGION   EU location for a new group; existing groups are not changed
    --yes               Confirm without prompting; requires a saved azd subscription

Only the named resource group may be created. No infrastructure is deployed.
HELP
      ;;
  esac
  if [[ "$command_name" == deploy ]]; then
    cat <<'HELP'

## Deploy options
    --check                      Inspect workload prerequisites without making changes
    --admin-password-file PATH   Use an operator-supplied password file (deploy or reset)
    --reset-admin-password       Reset the deployed App login without redeploying
    --app-ref REF                Verify an alternate App ref with --check
    --flow-ref REF               Verify an alternate Flow ref with --check
    --yes                        Confirm billable workload deployment or App password reset without prompting

Missing App admin credentials are generated on the first rollout and stored in
Key Vault. Run ./azethel deploy --check before the billable rollout. With no mode flag,
deploy builds the reviewed pins, prepares databases and credentials, rolls out
App and Flow, and publishes App over managed HTTPS. Reset uses the pinned App
bootstrap tool; both operations accept --admin-password-file to override
generation. Never pass a password as a command-line argument.
It does not repair Azure infrastructure prerequisites.
HELP
  fi
  if [[ "$command_name" == deprovision ]]; then
    cat <<'HELP'

## Deprovision options
    --yes    Confirm deleting ALL resources/data in the selected azd resource group.
    --purge  Also permanently delete matching soft-deleted azEthel Key Vaults and Cognitive Services/Foundry accounts if Azure allows it.

Local settings are preserved. Azure purge protection cannot be overridden.
HELP
  fi
  case "$command_name" in
    diagnose|refs)
      if [[ "$command_name" == refs ]]; then printf '\n## Source options\n'; fi
      printf '%s\n' '    --app-ref REF                   App branch, tag or full commit SHA' \
        '    --flow-ref REF                  Flow branch, tag or full commit SHA' ;;
  esac
}

cli_command_options() {
  case "$1" in
    diagnose) printf '%s\n' '--location --ai-location --kubernetes-version --postgres-version --postgres-sku-name --postgres-sku-tier --ai-mode --skip-postgres --check-refs --check-azure --managed-domain --app-ref --flow-ref' ;;
    refs) printf '%s\n' '--app-ref --flow-ref' ;;
    estimate) printf '%s\n' '--location --postgres-sku-name --postgres-sku-tier' ;;
    create-or-use) printf '%s\n' '--location --yes' ;;
    provision) printf '%s\n' '--location --ai-location --kubernetes-version --postgres-version --postgres-sku-name --postgres-sku-tier --skip-postgres --skip-foundry-user-role --remove-foundry-user-role --yes --create-resource-group --project-prefix --fix-key-vault-access' ;;
    validate) printf '%s\n' '--location --ai-location --kubernetes-version --postgres-version --postgres-sku-name --postgres-sku-tier --skip-postgres --deployed' ;;
    deploy) printf '%s\n' '--check --reset-admin-password --admin-password-file --app-ref --flow-ref --yes' ;;
    deprovision) printf '%s\n' '--yes --purge' ;;
  esac
}

cli_all_command_options() {
  local command
  for command in diagnose refs estimate create-or-use provision validate deploy deprovision; do
    cli_command_options "$command"
  done
}

cli_parse() {
  command_name='' output=text help=false no_progress=false verbose=false
  managed_domain=false check_deploy=false reset_admin=false
  admin_password_file=''
  skip_postgres=false skip_postgres_set=false skip_foundry_user_role=false remove_foundry_user_role=false yes=false deployed=false purge=false fix_key_vault_access=auto
  create_resource_group=false
  app_ref_set=false flow_ref_set=false app_ref='' flow_ref=''
  declare -gA overrides=()
  local -a positionals=() domain_flags=()
  local flag value key
  while (( $# )); do
    flag=${1%%=*}
    case "$flag" in
      -h|--help) help=true; shift ;;
      --version|-v) command_name=version; shift ;;
      -o?*) output=${1#-o}; output=${output#=}; shift ;;
      --reset-admin-password)
        [[ "$1" == "$flag" ]] || die 2 "--reset-admin-password takes no value."
        reset_admin=true
        domain_flags+=("$flag")
        shift ;;
      --no-color|--no-progress|--verbose|--check|--check-refs|--check-azure|--managed-domain|--skip-postgres|--skip-foundry-user-role|--remove-foundry-user-role|--yes|--deployed|--purge|--create-resource-group|--fix-key-vault-access)
        value=true
        [[ "$1" != *=* ]] || value=${1#*=}
        [[ "$value" == true || "$value" == false ]] || die 2 "$flag expects true or false."
        case "$flag" in
          --no-color) [[ "$value" == false ]] || export NO_COLOR=1 ;;
          --no-progress) no_progress=$value ;;
          --verbose) verbose=$value ;;
          --check) check_deploy=$value; domain_flags+=("$flag") ;;
          --check-refs|--check-azure)
            [[ "$value" == true ]] || die 2 "$flag cannot be disabled."
            domain_flags+=("$flag") ;;
          --managed-domain) managed_domain=$value; domain_flags+=("$flag") ;;
          --skip-postgres) skip_postgres=$value; skip_postgres_set=true; domain_flags+=("$flag") ;;
          --skip-foundry-user-role) skip_foundry_user_role=$value; domain_flags+=("$flag") ;;
          --remove-foundry-user-role) remove_foundry_user_role=$value; domain_flags+=("$flag") ;;
          --yes) yes=$value; domain_flags+=("$flag") ;;
          --deployed) deployed=$value; domain_flags+=("$flag") ;;
          --purge) purge=$value; domain_flags+=("$flag") ;;
          --create-resource-group) create_resource_group=$value; domain_flags+=("$flag") ;;
          --fix-key-vault-access) fix_key_vault_access=$value; domain_flags+=("$flag") ;;
        esac
        shift ;;
      -o|--output|--location|--ai-location|--kubernetes-version|--postgres-version|--postgres-sku-name|--postgres-sku-tier|--ai-mode|--app-ref|--flow-ref|--project-prefix|--admin-password-file)
        if [[ "$1" == *=* ]]; then value=${1#*=}; shift
        else (( $# >= 2 )) || die 2 "$flag requires a value."; value=$2; shift 2; fi
        case "$flag" in
          -o|--output) output=$value; continue ;;
          --app-ref) app_ref=$value; app_ref_set=true ;;
          --flow-ref) flow_ref=$value; flow_ref_set=true ;;
          --admin-password-file) admin_password_file=$value ;;
          *)
            case "$flag" in
              --location) key=AZURE_LOCATION ;; --ai-location) key=AZURE_AI_LOCATION ;;
              --kubernetes-version) key=AKS_KUBERNETES_VERSION ;; --postgres-version) key=POSTGRES_VERSION ;;
              --postgres-sku-name) key=POSTGRES_SKU_NAME ;; --postgres-sku-tier) key=POSTGRES_SKU_TIER ;;
              --ai-mode) key=AZURE_AI_MODE ;;
              --project-prefix) key=PROJECT_PREFIX ;;
            esac
            overrides[$key]=$value ;;
        esac
        domain_flags+=("$flag") ;;
      --) shift; positionals+=("$@"); break ;;
      -*) die 2 "Unknown option: $flag. Run ./azethel --help." ;;
      *) if [[ -z "$command_name" ]]; then command_name=$1; else positionals+=("$1"); fi; shift ;;
    esac
  done
  [[ "$output" == text || "$output" == json ]] || die 2 "--output must be text or json."
  case "$command_name" in
    ''|diagnose|refs|estimate|create-or-use|provision|validate|deploy|deprovision|menu|ui|version|completion|help) ;;
    *) die 2 "Unknown command. Run ./azethel --help." ;;
  esac
  if [[ "$command_name" == help ]]; then
    (( ${#positionals[@]} <= 1 )) || die 2 "Use: ./azethel help [command]"
    command_name=${positionals[0]:-}
    case "$command_name" in
      ''|diagnose|refs|estimate|create-or-use|provision|validate|deploy|deprovision|menu|ui|version|completion|az|azd) ;;
      *) die 2 "Unknown help command." ;;
    esac
    positionals=()
    help=true
  fi
  [[ "$command_name" != ui ]] || command_name=menu
  [[ -n "$command_name" ]] || help=true
  if [[ "$command_name" == create-or-use ]]; then
    (( ${#positionals[@]} == 1 )) || [[ "$help" == true ]] ||
      die 2 "Use: ./azethel create-or-use <resource-group> [--location REGION] [--yes]"
    resource_group_name=${positionals[0]:-}
  elif [[ "$command_name" != completion && ${#positionals[@]} -gt 0 ]]; then
    die 2 "Unexpected argument. Run ./azethel --help."
  fi
  for flag in "${domain_flags[@]}"; do
    cli_option_supported=false
    case " $(cli_command_options "$command_name") " in *" $flag "*) cli_option_supported=true ;; esac
    [[ "$cli_option_supported" == true ]] || die 2 "$flag is not supported by this command."
    if [[ "$command_name:$flag" == provision:--project-prefix ]]; then
      [[ "$create_resource_group" == true ]] || die 2 "--project-prefix requires --create-resource-group."
    fi
  done
  [[ "$skip_foundry_user_role" != true || "$remove_foundry_user_role" != true ]] ||
    die 2 "Use either --skip-foundry-user-role or --remove-foundry-user-role, not both."
  if [[ "$reset_admin" == true && ( "$check_deploy" == true ||
                                   "$app_ref_set" == true || "$flow_ref_set" == true ) ]]; then
    die 2 'Use --reset-admin-password without --check or source ref options.'
  fi
  [[ -z "$admin_password_file" || "$check_deploy" != true ]] ||
    die 2 '--admin-password-file cannot be used with the read-only --check.'
  [[ -z "$admin_password_file" || "$admin_password_file" == /* ]] ||
    die 2 '--admin-password-file must be an absolute path.'
  case "$command_name" in
    create-or-use|provision|validate|deploy|deprovision) [[ "$output" == text ]] || die 2 "$command_name supports text output only." ;;
  esac
  completion_shell=${positionals[0]:-}
  if [[ "$command_name" == completion && ${#positionals[@]} != 1 && "$help" != true ]]; then
    die 2 "Use: ./azethel completion bash|zsh|fish|powershell"
  fi
}
