bats_require_minimum_version 1.5.0

setup_cli() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TEST_ROOT="$BATS_TEST_TMPDIR/project"
  TOOLS="$BATS_TEST_TMPDIR/tools"
  mkdir -p "$TEST_ROOT" "$TOOLS"
  cp "$REPO_ROOT/azethel" "$TEST_ROOT/azethel"
  cp -R "$REPO_ROOT/scripts" "$REPO_ROOT/config" "$REPO_ROOT/infra" "$REPO_ROOT/k8s" "$TEST_ROOT/"
  cp "$REPO_ROOT/azure.yaml" "$TEST_ROOT/"
  CLI="$TEST_ROOT/azethel"
  TOOL_LOG="$BATS_TEST_TMPDIR/tools.log"
  export CLI TEST_ROOT TOOLS TOOL_LOG
  export PATH="$TOOLS:$PATH" TERM=dumb
  unset AZURE_ENV_NAME AZURE_RESOURCE_GROUP AZURE_SUBSCRIPTION_ID AZURE_TENANT_ID AZURE_LOCATION AZURE_AI_LOCATION
  unset POSTGRES_ADMIN_PASSWORD PROVISION_POSTGRES AZD_VALUES AZURE_AI_MODE AZURE_AI_ACTIVE_KEY
  unset AZURE_AI_EMBEDDING_DEPLOYMENT_NAME AZURE_AI_EMBEDDING_MODEL_NAME AZURE_AI_EMBEDDING_MODEL_VERSION
  unset AZURE_AI_EMBEDDING_SKU_NAME AZURE_AI_EMBEDDING_CAPACITY
  unset AZURE_AI_INFERENCE_DEPLOYMENT_NAME AZURE_AI_INFERENCE_MODEL_NAME AZURE_AI_INFERENCE_MODEL_VERSION
  unset AZURE_AI_INFERENCE_SKU_NAME AZURE_AI_INFERENCE_CAPACITY
  unset AKS_KUBERNETES_VERSION POSTGRES_VERSION POSTGRES_SKU_NAME POSTGRES_SKU_TIER
  cat >"$TOOLS/azd" <<'STUB'
#!/usr/bin/env bash
printf 'azd %s\n' "$*" >>"$TOOL_LOG"
if [[ -n "${CANCEL_PIDFILE:-}" ]]; then printf '%s\n' "$$" >"$CANCEL_PIDFILE"; exec sleep "$TOOL_DELAY"; fi
if [[ -n "${TOOL_DELAY:-}" ]]; then sleep "$TOOL_DELAY"; fi
if [[ "$1" == --cwd ]]; then [[ "$2" == "$TEST_ROOT" ]] || exit 8; shift 2; fi
case "$*" in
  'env list '*)
    name=$(sed -n 's/^AZURE_ENV_NAME="\(.*\)"$/\1/p' <<<"${AZD_VALUES:-}")
    jq -nc --arg name "${name:-fixture}" '[{Name:$name,IsDefault:true}]' ;;
  'env get-values --environment '*)
    [[ "${AZD_VALUES:-}" == *AZURE_ENV_NAME=* ]] || printf 'AZURE_ENV_NAME="%s"\n' "$4"
    printf '%s\n' "${AZD_VALUES:-}" ;;
  version) printf 'azd version fixture\n' ;;
  'auth login --check-status --no-prompt --output json')
    if [[ ${AZD_AUTH_FAIL:-false} == true ]]; then printf '{"status":"unauthenticated"}\n'
    else printf '{"status":"success"}\n'; fi ;;
  'auth token '*)
    payload=$(printf '{"oid":"%s","tid":"22222222-2222-2222-2222-222222222222"}' \
      "${AZD_PRINCIPAL:-33333333-3333-3333-3333-333333333333}" | base64 -w0 | tr '+/' '-_' | tr -d '=')
    printf '{"token":"x.%s.x"}\n' "$payload" ;;
  *) exit 9 ;;
esac
STUB
  cat >"$TOOLS/az" <<'STUB'
#!/usr/bin/env bash
printf 'az %s\n' "$*" >>"$TOOL_LOG"
case "$*" in
  'version --output json') printf '{"azure-cli":"2.94.0"}\n' ;;
  'bicep version') printf 'Bicep CLI version fixture\n' ;;
  'bicep build '*) printf '{}\n' ;;
  'acr build --help') printf 'ACR build fixture\n' ;;
  *) exit 9 ;;
esac
STUB
  cat >"$TOOLS/kubectl" <<'STUB'
#!/usr/bin/env bash
printf 'kubectl %s\n' "$*" >>"$TOOL_LOG"
case "$*" in
  'version --client '*) printf '{"clientVersion":{"minor":"36+"}}\n' ;;
  'kustomize '*) printf 'kind: Namespace\n' ;;
  *) exit 9 ;;
esac
STUB
  cat >"$TOOLS/kubelogin" <<'STUB'
#!/usr/bin/env bash
printf 'kubelogin fixture\n'
STUB
  cat >"$TOOLS/curl" <<'STUB'
#!/usr/bin/env bash
printf 'unexpected curl\n' >>"$TOOL_LOG"
exit 7
STUB
  cat >"$TOOLS/go" <<'STUB'
#!/usr/bin/env bash
printf 'Go must not run\n' >&2
exit 99
STUB
  chmod +x "$CLI" "$TOOLS/az" "$TOOLS/azd" "$TOOLS/kubectl" "$TOOLS/kubelogin" "$TOOLS/curl" "$TOOLS/go"
}
