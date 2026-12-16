#!/usr/bin/env bash

source_resolve() {
  local index=$1 name url ref expected selected=false file marker content candidate resolved row_hash row_ref
  local -a candidates=() matches=()
  SOURCE_ERROR=''
  SOURCE_COMMIT=''
  jq ".[$index]" "$root/config/sources.json" >"$work/source.json"
  name=$(jq -r .name "$work/source.json")
  local RUN_TITLE="Checking $name source"
  url=$(jq -r .url "$work/source.json")
  ref=$(jq -r .ref "$work/source.json")
  expected=$(jq -r .commit "$work/source.json")
  case "$name" in
    ethelapp) if [[ "$app_ref_set" == true ]]; then ref=$app_ref; selected=true; fi ;;
    ethelflow) if [[ "$flow_ref_set" == true ]]; then ref=$flow_ref; selected=true; fi ;;
  esac
  if [[ "$ref" =~ ^[0-9a-fA-F]{40}$ ]]; then
    ref=${ref,,}
    [[ "$selected" != true ]] || expected=$ref
  else
    if [[ -z "$ref" || "$ref" == -* || ( "$ref" == refs/* && "$ref" != refs/heads/* && "$ref" != refs/tags/* ) ]]; then
      SOURCE_ERROR='Use a branch, tag or full commit SHA.'; return 1
    fi
    if [[ "$ref" == refs/* ]]; then candidates=("$ref")
    else candidates=("refs/heads/$ref" "refs/tags/$ref"); fi
    for candidate in "${candidates[@]}"; do
      if ! run_capture "$work/git.out" 60 git check-ref-format "$candidate"; then
        SOURCE_ERROR='Invalid Git ref.'; return 1
      fi
    done
    if ! run_capture "$work/git.out" 60 git ls-remote --refs -- "$url" "${candidates[@]}"; then
      SOURCE_ERROR="Cannot list source refs: $RUN_ERROR"; return 1
    fi
    while read -r _ row_ref; do
      for candidate in "${candidates[@]}"; do [[ "$row_ref" != "$candidate" ]] || matches+=("$candidate"); done
    done <"$work/git.out"
    if (( ${#matches[@]} != 1 )); then SOURCE_ERROR='Source ref is missing or ambiguous; use refs/heads/ or refs/tags/ explicitly.'; return 1; fi
    ref=${matches[0]}
    [[ "$selected" != true ]] || expected=''
  fi
  local repository="$work/source-$index"
  mkdir "$repository"
  if ! run_capture "$work/git.out" 60 git -C "$repository" init --quiet ||
    ! run_capture "$work/git.out" 60 git -C "$repository" fetch --quiet --depth=1 --no-tags -- "$url" "$ref" ||
    ! run_capture "$work/git.out" 60 git -C "$repository" rev-parse --verify 'FETCH_HEAD^{commit}'; then
    SOURCE_ERROR="Cannot fetch source commit: $RUN_ERROR"; return 1
  fi
  resolved=$(cat "$work/git.out")
  if [[ ! "$resolved" =~ ^[0-9a-f]{40}$ || ( -n "$expected" && "$resolved" != "$expected" ) ]]; then
    SOURCE_ERROR='Resolved source commit does not match the expected pin.'; return 1
  fi
  while IFS= read -r file; do
    if ! run_capture "$work/git.out" 60 git -C "$repository" ls-tree '--format=%(objecttype)' "$resolved" -- "$file"; then
      SOURCE_ERROR="Cannot inspect source files: $RUN_ERROR"; return 1
    fi
    if [[ "$(cat "$work/git.out")" != blob ]]; then SOURCE_ERROR="Source lacks required file: $file"; return 1; fi
  done < <(jq -r '.files[]' "$work/source.json")
  while IFS= read -r file; do
    if ! run_capture "$work/git.out" 60 git -C "$repository" show "$resolved:$file"; then
      SOURCE_ERROR="Cannot inspect build contract: $RUN_ERROR"; return 1
    fi
    content=$(cat "$work/git.out")
    while IFS= read -r marker; do
      if [[ "$content" != *"$marker"* ]]; then SOURCE_ERROR="Source lacks a required build contract in $file."; return 1; fi
    done < <(jq -r --arg file "$file" '.markers[$file][]' "$work/source.json")
  done < <(jq -r '.markers | keys[]' "$work/source.json")
  SOURCE_COMMIT=$resolved
}

source_manifest_validate() {
  jq -e '
    def safe: type == "string" and length > 0 and (test("[[:cntrl:]]") | not);
    type == "array" and length > 0 and ([.[].name] | unique | length) == length and
    all(.[]; (.name | safe) and (.url | safe and (startswith("https://") or startswith("file://"))) and
      (.ref | safe) and (.commit | test("^[0-9a-f]{40}$")) and
      (.files | type == "array" and length > 0 and all(.[]; safe)) and
      (.markers | type == "object" and all(to_entries[]; (.key | safe) and
        (.value | type == "array" and all(.[]; safe)))))' "$root/config/sources.json" >/dev/null ||
    die 1 "Invalid source contract manifest."
}

command_refs() {
  if ! command -v git >/dev/null 2>&1; then
    report_add git FAIL 'Install Git and rerun source verification.'
    report_step 'Install Git and rerun refs.'
    return 0
  fi
  source_manifest_validate
  local index name
  for (( index=0; index<$(jq length "$root/config/sources.json"); index++ )); do
    name=$(jq -r --argjson index "$index" '.[$index].name' "$root/config/sources.json")
    if source_resolve "$index"; then report_add "$name" PASS "$SOURCE_COMMIT"
    else report_add "$name" FAIL "$SOURCE_ERROR"; fi
  done
  report_step 'Refs verify source contracts, not successful image builds or application deployment.'
}
