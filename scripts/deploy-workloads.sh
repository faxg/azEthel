#!/usr/bin/env bash

# shellcheck source=scripts/foundry-runtime.sh
source "$root/scripts/foundry-runtime.sh"

deploy_managed_domain_valid() {
  [[ "$1" =~ ^[0-9a-f]{24}\.[a-z0-9-]+\.aksapp\.io$ ]]
}

deploy_render_https() {
  local domain app_source flow_source
  domain=$(<"$work/deploy-domain")
  deploy_managed_domain_valid "$domain" || die 1 'Cannot render HTTPS without a verified managed AKS domain.'
  app_source=$(deploy_source_link 0) && flow_source=$(deploy_source_link 1) ||
    die 1 'Cannot resolve the corresponding source archives for the public release.'
  ETHELAPP_PUBLIC_HOST="ethel.$domain" ETHELAPP_SOURCE_URL="$app_source" ETHELFLOW_SOURCE_URL="$flow_source" \
    envsubst '${ETHELAPP_PUBLIC_HOST} ${ETHELAPP_SOURCE_URL} ${ETHELFLOW_SOURCE_URL}' \
    <"$root/k8s/templates/managed-https.yaml.in" >"$work/managed-https.yaml" ||
    die 1 'Cannot render managed HTTPS resources.'
}

deploy_source_link() {
  jq -er --argjson index "$1" '
    .[$index] | select((.url | test("^https://gitlab\\.com/[A-Za-z0-9._/-]+\\.git$")) and
      (.commit | test("^[0-9a-f]{40}$")))
    | (.url | rtrimstr(".git")) + "/-/archive/" + .commit + "/" + .name + "-" + .commit + ".tar.gz"
  ' "$root/config/sources.json"
}

deploy_render_private() {
  local blob_endpoint
  local rendered="$work/private-workloads"
  deploy_image_refs
  blob_endpoint=$(jq -er '.blobEndpoint' "$work/deploy-storage.json") ||
    die 1 'The verified Storage account did not return a Blob endpoint.'

  mkdir "$rendered" || die 1 'Cannot create private render directory.'
  jq -n --arg app_image "$deploy_app_image" --arg flow_image "$deploy_flow_image" \
    --arg blob_endpoint "$blob_endpoint" --arg document_container "${env_values[DOCUMENT_CONTAINER_NAME]}" \
    --arg runtime_client "${env_values[RUNTIME_IDENTITY_CLIENT_ID]}" --arg vault "${env_values[KEY_VAULT_NAME]}" \
    --arg tenant "${env_values[AZURE_TENANT_ID]}" -f "$root/scripts/filters/workloads.jq" \
    >"$rendered/workloads.json" || die 1 'Cannot render private workloads.'
  jq 'del(.items[] | select(.kind == "Deployment"))' "$rendered/workloads.json" >"$rendered/support.json" ||
    die 1 'Cannot assemble private workload support resources.'

  foundry_runtime_render "${env_values[AZURE_TENANT_ID]}" "${env_values[AI_ACCOUNT_ENDPOINT]}" \
    "${env_values[AI_EMBEDDING_DEPLOYMENT_NAME]}" "${env_values[AI_INFERENCE_DEPLOYMENT_NAME]}" \
    "${env_values[RUNTIME_IDENTITY_CLIENT_ID]}" "${env_values[KEY_VAULT_NAME]}" \
    >"$rendered/foundry.yaml" ||
    die 1 "Cannot render the Foundry catalog and CSI bindings: ${FOUNDRY_RUNTIME_ERROR:-template rendering failed}."
  cp "$work/build-ethelflow/k8s/derivation_registry.yaml" "$rendered/derivations.yaml" ||
    die 1 'The verified Flow build export is missing its derivation registry.'
  jq -n '{
    apiVersion:"kustomize.config.k8s.io/v1beta1", kind:"Kustomization", namespace:"ethel",
    resources:["support.json","foundry.yaml","derivations.yaml"]
  }' >"$rendered/kustomization.yaml" || die 1 'Cannot assemble private workload resources.'
  deploy_run 'Rendering private Kubernetes workload support' 45 "$work/private-support.yaml" \
    kubectl kustomize "$rendered" || die 1 "Cannot render private Kubernetes workload support: $RUN_ERROR"
}

deploy_image_refs() {
  local registry=${env_values[ACR_LOGIN_SERVER]}
  deploy_app_image=$(jq -er '.image' "$work/image-ethelapp.json") &&
    deploy_flow_image=$(jq -er '.image' "$work/image-ethelflow.json") ||
    die 1 'Verified build evidence is required before rendering workloads.'
  [[ "$deploy_app_image" =~ ^"$registry"/ethelapp@sha256:[0-9a-f]{64}$ &&
    "$deploy_flow_image" =~ ^"$registry"/ethelflow@sha256:[0-9a-f]{64}$ ]] ||
    die 1 'Workload images must use immutable digests in the selected registry.'
}

deploy_render_setup() {
  local app_admin_secret bootstrap_principal
  deploy_image_refs
  app_admin_secret=$(<"$work/deploy-app-admin-secret")
  bootstrap_principal=$(<"$work/deploy-bootstrap-identity")
  [[ -n "$app_admin_secret" && -n "$bootstrap_principal" ]] ||
    die 1 'Verified App administrator and bootstrap identity settings are required.'
  jq -n --arg app_image "$deploy_app_image" --arg flow_image "$deploy_flow_image" \
    --arg client "${env_values[BOOTSTRAP_IDENTITY_CLIENT_ID]}" --arg tenant "${env_values[AZURE_TENANT_ID]}" \
    --arg vault "${env_values[KEY_VAULT_NAME]}" --arg postgres "${env_values[POSTGRES_FQDN]}" \
    --arg admin_secret "$app_admin_secret" --arg principal "$bootstrap_principal" \
    --arg endpoint "${env_values[AI_ACCOUNT_ENDPOINT]}" --arg embedding "${env_values[AI_EMBEDDING_DEPLOYMENT_NAME]}" \
    --arg inference "${env_values[AI_INFERENCE_DEPLOYMENT_NAME]}" \
    --rawfile bootstrap "$root/scripts/bootstrap-databases.py" \
    --rawfile smoke "$root/scripts/smoke-workload.py" \
    --rawfile verify "$root/scripts/verify-schema.py" \
    -f "$root/scripts/filters/setup-jobs.jq" >"$work/setup-jobs.json" ||
    die 1 'Cannot render database setup Jobs.'
}
