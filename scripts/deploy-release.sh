#!/usr/bin/env bash

deploy_kube() {
  local title=$1 limit=$2 output_file=$3
  shift 3
  deploy_run "$title" "$limit" "$output_file" "${release_kube[@]}" "$@" ||
    die 1 "$title failed: $RUN_ERROR"
}

deploy_apply() {
  deploy_kube "$1" 90 "$work/apply.out" apply -f "$2"
}

deploy_job() {
  local stage=$1 job deadline=$((SECONDS + 660))
  jq -e --arg stage "$stage" '.[$stage] | .metadata.generateName = (.metadata.name + "-") | del(.metadata.name)' \
    "$work/setup-jobs.json" >"$work/current-job.json" || die 1 "Cannot render the $stage Job."
  deploy_kube "Starting $stage" 45 "$work/started-job.json" create -f "$work/current-job.json" -o json
  job=$(jq -er '.metadata.name | select(test("^[a-z0-9-]+$"))' "$work/started-job.json") ||
    die 1 "Cannot identify the started $stage Job."
  while (( SECONDS < deadline )); do
    deploy_kube "Checking Job $job" 30 "$work/job-status.json" get job "$job" -o json
    if jq -e 'any(.status.conditions[]?; .type == "Failed" and .status == "True")' "$work/job-status.json" >/dev/null; then
      die 1 "Job $job failed. Inspect its status and logs in namespace ethel before clearing the release lock."
    fi
    if jq -e 'any(.status.conditions[]?; .type == "Complete" and .status == "True")' "$work/job-status.json" >/dev/null; then
      printf 'PASS - %s\n' "$stage"
      return
    fi
    sleep 5
  done
  die 1 "Timed out waiting for Job $job. Do not retry until it has stopped."
}

deploy_wait_nodes() {
  local deadline=$((SECONDS + 900))
  while (( SECONDS < deadline )); do
    deploy_kube 'Checking the application node' 30 "$work/application-nodes.json" \
      get nodes -l azethel.org/workload=application -o json
    if jq -e 'any(.items[];
      .spec.unschedulable != true and any(.status.conditions[]?; .type == "Ready" and .status == "True") and
      (.status.allocatable.cpu | if endswith("m") then rtrimstr("m") | tonumber else tonumber * 1000 end) >= 1000 and
      (.status.allocatable.memory | rtrimstr("Ki") | tonumber) >= 2621440
    )' "$work/application-nodes.json" >/dev/null; then
      return
    fi
    sleep 10
  done
  die 1 'The application node did not become Ready with at least 1 allocatable CPU and 2.5 GiB of memory.'
}

deploy_wave() {
  local wave=$1 names name
  jq -e --arg wave "$wave" '
    .items |= map(select(.kind == "Deployment" and
      (if $wave == "agents" then (.metadata.name != "ethelflow" and .metadata.name != "ethelapp" and
        .metadata.name != "derivation-worker") else .metadata.name == $wave end)))
    | select(.items | length > 0)
  ' "$work/private-workloads/workloads.json" >"$work/wave.json" || die 1 "Cannot render the $wave rollout."
  names=$(jq -er '.items[].metadata.name' "$work/wave.json") || die 1 "Cannot identify the $wave deployments."
  deploy_apply "Applying $wave" "$work/wave.json"
  while IFS= read -r name; do
    deploy_kube "Waiting for $name" 630 "$work/rollout.out" rollout status "deployment/$name" --timeout=600s
  done <<<"$names"
  printf 'PASS - %s rollout\n' "$wave"
}

deploy_verify_https() {
  local host=$1 deadline=$((SECONDS + 600)) status
  deploy_kube 'Waiting for the managed HTTPS Gateway' 630 "$work/gateway-wait.out" \
    wait gateway/ethelapp --for=condition=Programmed --timeout=600s
  while (( SECONDS < deadline )); do
    deploy_kube 'Checking the App HTTPS route' 30 "$work/route.json" get httproute ethelapp -o json
    if jq -e 'any(.status.parents[]?; .parentRef.name == "ethelapp" and
      any(.conditions[]?; .type == "Accepted" and .status == "True") and
      any(.conditions[]?; .type == "ResolvedRefs" and .status == "True"))' "$work/route.json" >/dev/null &&
      deploy_run 'Checking public DNS, TLS and App readiness' 20 "$work/http-status" \
        curl --silent --show-error --proto '=https' --max-time 15 --output /dev/null \
        --write-out '%{http_code}' "https://$host/readyz"; then
      status=$(<"$work/http-status")
      [[ "$status" != 200 ]] || return 0
    fi
    sleep 10
  done
  die 1 'The App HTTPS route did not return HTTP 200 on /readyz with a trusted certificate.'
}

deploy_release() {
  local app_commit=$1 flow_commit=$2 lock_id verified host
  local -a release_kube=(kubectl --kubeconfig "$work/kubeconfig" --namespace ethel)
  host="ethel.$(<"$work/deploy-domain")"
  lock_id=$(basename "$work")
  deploy_apply 'Ensuring the workload namespace exists' "$root/k8s/base/namespace.yaml"
  if ! deploy_run 'Acquiring the ethel release lock' 45 "$work/release-lock.out" \
    "${release_kube[@]}" create configmap azethel-release-lock --from-literal="owner=$lock_id"; then
    die 1 'Cannot acquire the ethel release lock. Inspect the existing lock and Jobs before retrying.'
  fi
  printf '%s\n' 'Release lock acquired. It is retained on failure or interruption for safe recovery.'

  printf '%s\n' 'Building the pinned App and Flow images in ACR.'
  deploy_build_images "$app_commit" "$flow_commit"
  deploy_render_private
  deploy_render_setup
  deploy_render_https
  deploy_run 'Rendering the application node pool' 45 "$work/platform.yaml" \
    kubectl kustomize "$root/k8s/overlays/azure-demo" || die 1 "Cannot render the platform: $RUN_ERROR"
  deploy_apply 'Applying workload node pool settings' "$work/platform.yaml"
  deploy_wait_nodes

  deploy_apply 'Applying private services, policies and runtime bindings' "$work/private-support.yaml"
  jq -e '.support' "$work/setup-jobs.json" >"$work/setup-support.json" ||
    die 1 'Cannot render setup Job prerequisites.'
  deploy_apply 'Applying setup Job bindings' "$work/setup-support.json"
  deploy_job databases
  deploy_job flow_migration
  deploy_job app_migration
  deploy_job app_client
  deploy_job app_admin
  deploy_job dependencies
  deploy_wave agents
  deploy_wave derivation-worker
  deploy_wave ethelflow
  deploy_wave ethelapp
  deploy_apply 'Applying managed HTTPS resources' "$work/managed-https.yaml"
  deploy_verify_https "$host"

  jq -n --arg url "https://$host" --slurpfile app "$work/image-ethelapp.json" \
    --slurpfile flow "$work/image-ethelflow.json" '{
      apiVersion: "v1", kind: "ConfigMap", metadata: {namespace: "ethel", name: "azethel-release"},
      data: {url: $url, "ethelapp.json": ($app[0] | tojson), "ethelflow.json": ($flow[0] | tojson)}
    }' >"$work/release-evidence.json" || die 1 'Cannot assemble release evidence.'
  deploy_apply 'Recording the verified workload release' "$work/release-evidence.json"
  deploy_kube 'Verifying release lock ownership' 30 "$work/verified-lock.json" get configmap azethel-release-lock -o json
  verified=$(jq -er '.data.owner' "$work/verified-lock.json") || die 1 'Cannot verify release lock ownership.'
  [[ "$verified" == "$lock_id" ]] || die 1 'Release lock ownership changed; refusing to remove it.'
  jq -e 'select((.metadata.uid | length > 0) and (.metadata.resourceVersion | length > 0)) |
    {apiVersion:"v1",kind:"DeleteOptions",preconditions:{uid:.metadata.uid,resourceVersion:.metadata.resourceVersion}}
  ' "$work/verified-lock.json" >"$work/unlock.json" || die 1 'Cannot verify the exact release lock version.'
  deploy_kube 'Releasing the workload lock' 45 "$work/unlock.out" \
    delete --raw /api/v1/namespaces/ethel/configmaps/azethel-release-lock -f "$work/unlock.json"
  printf 'App is ready over HTTPS: https://%s\n' "$host"
  printf '%s\n' 'Browser acceptance is still required: sign in, chat, retrieve a document, and exercise attachments and OCR.'
}
