#!/usr/bin/env bash

# The source resolver has already fetched and verified each commit in source-N.
deploy_build_image() {
  local name=$1 index=$2 commit=$3 dockerfile=$4
  shift 4
  local context="$work/build-$name" archive="$work/build-$name.tar" run="$work/acr-$name.json"
  local registry=${env_values[ACR_LOGIN_SERVER]} evidence=$work/image-$name.json
  local -a target=(--registry "${env_values[ACR_NAME]}" --resource-group "${env_values[AZURE_RESOURCE_GROUP]}"
    --subscription "${env_values[AZURE_SUBSCRIPTION_ID]}")

  [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die 1 "Cannot build $name without a verified source commit."
  mkdir "$context" || die 1 "Cannot create the $name build context."
  deploy_run "Exporting $name source" 120 "$archive" \
    git -C "$work/source-$index" archive --format=tar "$commit" ||
    die 1 "Cannot export $name source: $RUN_ERROR"
  deploy_run "Unpacking $name source" 120 "$work/extract.out" tar -xf "$archive" -C "$context" ||
    die 1 "Cannot unpack $name source: $RUN_ERROR"
  [[ -f "$context/$dockerfile" && ! -L "$context/$dockerfile" ]] ||
    die 1 "The verified $name export is missing its Dockerfile."

  # Azure rejects even redundant extension DDL from the restricted migration owner.
  if [[ "$name:$commit" == ethelflow:ba14c73b38d3a4a7ced312b2894631cf7e8fd555 ]]; then
    deploy_run 'Adapting the pinned Flow migrations for Azure PostgreSQL' 30 "$work/flow-patch.out" \
      git -C "$context" apply "$root/scripts/patches/ethelflow-azure-extensions.patch" ||
      die 1 "Cannot adapt the pinned Flow migrations: $RUN_ERROR"
  fi

  deploy_run "Building $name in ACR" 1920 "$run" az acr build "${target[@]}" \
    --image "$name:$commit-{{.Run.ID}}" --file "$context/$dockerfile" --platform linux/amd64 \
    --timeout 1800 --no-logs --output json --only-show-errors "$@" "$context" ||
    die 1 "Cannot verify the $name ACR build: $RUN_ERROR Check the Azure CLI command log and ACR Tasks before retrying; the run may still be active. Review logs for secrets before sharing."

  jq -e --arg registry "$registry" --arg repository "$name" --arg commit "$commit" '
    select(.status == "Succeeded" and (.runId | type == "string" and test("^[A-Za-z0-9-]+$")))
    | .runId as $run
    | [.outputImages[] | select(.registry == $registry and .repository == $repository
      and .tag == ($commit + "-" + $run) and (.digest | type == "string" and test("^sha256:[0-9a-f]{64}$")))]
    | select(length == 1) | .[0] |
    {commit: $commit, runId: $run, image: ($registry + "/" + $repository + "@" + .digest)}
  ' "$run" >"$evidence" ||
    die 1 "ACR did not return a successful $name build with one matching image digest. Check ACR Tasks before retrying."
}

deploy_build_images() {
  deploy_build_image ethelapp 0 "$1" backend/Dockerfile --build-arg "VCS_REF=$1"
  deploy_build_image ethelflow 1 "$2" ethelflow.Dockerfile --target runtime \
    --build-arg "SOURCE_REVISION=$2" --build-arg ETHELFLOW_INSTALL_AZURE_BLOB=1
}
