#!/usr/bin/env bash
# Shared CLI state: root, work, settings, COST_FILE and report/run helpers.
# shellcheck disable=SC2154

# Only absolute HTTPS URLs on the exact retail API host are followed. Relative
# redirects are deliberately unsupported; curl never resolves redirects for us.
pricing_trusted_url() {
  [[ $1 =~ ^https://prices[.]azure[.]com/[^[:space:]\\#]*$ ]]
}

pricing_clock() {
  PRICING_NOW=$SECONDS
}

pricing_budget() {
  local deadline=$1 maximum=$2
  pricing_clock
  PRICING_SECONDS=$((deadline - PRICING_NOW))
  if ((PRICING_SECONDS <= 0)); then
    PRICING_EXHAUSTED=1
    PRICING_ERROR='The shared 120-second pricing operation budget was exhausted; no further prices were requested.'
    return 1
  fi
  ((PRICING_SECONDS > maximum)) && PRICING_SECONDS=$maximum
  return 0
}

pricing_capture() {
  local output=$1 deadline=$2 maximum=$3 message=$4
  shift 4
  pricing_budget "$deadline" "$maximum" || return 1
  if ! run_capture "$output" "$PRICING_SECONDS" "$@"; then
    if pricing_budget "$deadline" "$maximum"; then
      PRICING_ERROR=$message
    fi
    return 1
  fi
  pricing_budget "$deadline" "$maximum"
}

pricing_fetch() {
  local url=$1 output=$2 prefix=$3 deadline=$4
  local RUN_TITLE='Retrieving Azure retail prices'
  local headers="${prefix}.headers" body="${prefix}.body" metadata="${prefix}.http"
  local parsed="${prefix}.page" records="${prefix}.records" link="${prefix}.link"
  local status next line key location bytes remaining connect
  local pages=0 redirects=0 consumed=0 locations
  local -A visited=()
  PRICING_ERROR=''
  : >"$output"

  pricing_budget "$deadline" 20 || return 1
  if ! command -v curl >/dev/null 2>&1; then
    PRICING_ERROR='curl is required to retrieve Azure retail prices.'
    return 1
  fi
  while ((pages < 20)); do
    if ! pricing_trusted_url "$url"; then
      PRICING_ERROR='Azure retail prices returned an untrusted or unsupported URL.'
      return 1
    fi
    if [[ -n ${visited[$url]+present} ]]; then
      PRICING_ERROR='Azure retail prices returned a repeated pagination or redirect URL.'
      return 1
    fi
    visited["$url"]=1
    pricing_budget "$deadline" 20 || return 1
    remaining=$PRICING_SECONDS
    connect=$((remaining < 5 ? remaining : 5))

    # The file limit also bounds chunked bodies on older curl versions, where
    # --max-filesize only checks Content-Length. Disable user curl configuration.
    if ! run_capture "$metadata" "$remaining" \
      bash -c 'ulimit -f 8192 || exit 1; exec curl "$@"' azethel-prices \
      -q --silent --show-error --globoff --proto '=https' --proto-redir '=https' \
      --max-redirs 0 --connect-timeout "$connect" --max-time "$remaining" \
      --max-filesize 8388608 --dump-header "$headers" --output "$body" \
      --write-out '%{http_code}' --url "$url"; then
      if pricing_budget "$deadline" 20; then
        PRICING_ERROR='Azure retail prices could not be retrieved within network, time, or size limits.'
      fi
      return 1
    fi
    pricing_budget "$deadline" 15 || return 1
    if [[ ! -f $body || ! -f $headers ]]; then
      PRICING_ERROR='Azure retail prices returned an incomplete HTTP response.'
      return 1
    fi
    bytes=$(wc -c <"$body")
    bytes=${bytes//[[:space:]]/}
    if [[ ! $bytes =~ ^[0-9]+$ ]] || ((bytes > 8388608 - consumed)); then
      PRICING_ERROR='Azure retail prices exceeded the 8 MiB lookup body limit.'
      return 1
    fi
    consumed=$((consumed + bytes))
    status=$(<"$metadata")
    case "$status" in
      200) ;;
      301|302|303|307|308)
        redirects=$((redirects + 1))
        if ((redirects > 5)); then
          PRICING_ERROR='Azure retail prices exceeded the redirect limit.'
          return 1
        fi
        location='' locations=0
        while IFS= read -r line || [[ -n $line ]]; do
          pricing_budget "$deadline" 15 || return 1
          line=${line%$'\r'}
          # Ignore proxy/interim response headers preceding the final response.
          if [[ $line == HTTP/* ]]; then
            location='' locations=0
          fi
          key=${line%%:*}
          if [[ ${key,,} == location && $line == *:* ]]; then
            locations=$((locations + 1))
            location=${line#*:}
            location=${location#"${location%%[![:space:]]*}"}
            location=${location%"${location##*[![:space:]]}"}
          fi
        done <"$headers"
        if ((locations != 1)) || ! pricing_trusted_url "$location"; then
          PRICING_ERROR='Azure retail prices returned an untrusted or unsupported redirect URL.'
          return 1
        fi
        url=$location
        continue
        ;;
      [0-9][0-9][0-9])
        PRICING_ERROR="Azure retail prices returned HTTP $status; retry later."
        return 1
        ;;
      *)
        PRICING_ERROR='Azure retail prices returned an invalid HTTP status.'
        return 1
        ;;
    esac

    pricing_capture "$parsed" "$deadline" 15 \
      'Azure retail prices returned malformed or unsupported price data.' \
      jq -Rsc -L "$root/scripts/filters" --arg mode page -f "$root/scripts/filters/prices.jq" "$body" || return 1
    pricing_capture "$records" "$deadline" 15 'Azure retail prices could not be processed.' \
      jq -c '.items[]' "$parsed" || return 1
    if ! cat "$records" >>"$output"; then
      PRICING_ERROR='Azure retail prices could not be processed.'
      return 1
    fi
    pages=$((pages + 1))
    pricing_capture "$link" "$deadline" 15 'Azure retail prices could not be processed.' \
      jq -r '.next // empty' "$parsed" || return 1
    next=$(<"$link")
    if [[ -z $next ]]; then
      return 0
    fi
    url=$next
  done
  PRICING_ERROR='Azure retail prices exceeded the 20 page lookup limit.'
  return 1
}

command_estimate() {
  local plan="$work/pricing-plan.json" responses="$work/pricing-responses.jsonl"
  local requests="$work/pricing-requests.tsv" completed="$work/cost-completed.json"
  local id url items response deadline
  local RUN_TITLE='Preparing price estimate'
  PRICING_EXHAUSTED=0
  pricing_clock
  deadline=$((PRICING_NOW + 120))
  COST_FILE="$work/cost.json"
  if ! pricing_capture "$plan" "$deadline" 15 'Could not prepare the approximate price lookup.' \
    jq -n -L "$root/scripts/filters" --arg mode plan \
    --arg location "${settings[AZURE_LOCATION]-}" \
    --arg sku "${settings[POSTGRES_SKU_NAME]-}" \
    --arg tier "${settings[POSTGRES_SKU_TIER]-}" \
    -f "$root/scripts/filters/prices.jq"; then
    report_add pricing FAIL 'Could not prepare the approximate price lookup.'
    COST_FILE=''
    return 1
  fi
  # Prepare a valid all-UNKNOWN report before retrieval. If the shared deadline
  # expires, do not start more JSON processing just to assemble partial results.
  if ! pricing_capture "$COST_FILE" "$deadline" 15 'Could not prepare the budget-limited estimate.' \
    jq -L "$root/scripts/filters" --arg mode budget -f "$root/scripts/filters/prices.jq" "$plan"; then
    report_add pricing FAIL 'Could not prepare the approximate price estimate.'
    COST_FILE=''
    return 1
  fi
  if ! pricing_capture "$requests" "$deadline" 15 'Could not prepare the retail price requests.' \
    jq -r '.requests[] | [.id, .url] | @tsv' "$plan"; then
    if ((PRICING_EXHAUSTED)); then
      : >"$requests"
    else
      report_add pricing FAIL 'Could not prepare the retail price requests.'
      COST_FILE=''
      return 1
    fi
  fi
  : >"$responses"
  while IFS=$'\t' read -r id url; do
    items="$work/pricing-$id.items"
    response="$work/pricing-$id.response"
    if pricing_fetch "$url" "$items" "$work/pricing-$id" "$deadline"; then
      if ! pricing_capture "$response" "$deadline" 15 'Could not collect the approximate price lookup.' \
        jq -sc --arg id "$id" '{id:$id, items:., error:null}' "$items"; then
        ((PRICING_EXHAUSTED)) && break
        report_add pricing FAIL 'Could not collect the approximate price lookup.'
        COST_FILE=''
        return 1
      fi
    else
      ((PRICING_EXHAUSTED)) && break
      if ! pricing_capture "$response" "$deadline" 15 'Could not collect the approximate price lookup.' \
        jq -nc --arg id "$id" --arg error "$PRICING_ERROR" \
        '{id:$id, items:[], error:$error}'; then
        ((PRICING_EXHAUSTED)) && break
        report_add pricing FAIL 'Could not collect the approximate price lookup.'
        COST_FILE=''
        return 1
      fi
    fi
    if ! cat "$response" >>"$responses"; then
      report_add pricing FAIL 'Could not collect the approximate price lookup.'
      COST_FILE=''
      return 1
    fi
  done <"$requests"
  if ((!PRICING_EXHAUSTED)); then
    RUN_TITLE='Calculating price estimate'
    if pricing_capture "$completed" "$deadline" 15 'Could not assemble the approximate price estimate.' \
      jq -s -L "$root/scripts/filters" --arg mode estimate -f "$root/scripts/filters/prices.jq" "$plan" "$responses"; then
      if ! mv "$completed" "$COST_FILE"; then
        report_add pricing FAIL 'Could not save the approximate price estimate.'
        COST_FILE=''
        return 1
      fi
    elif ((!PRICING_EXHAUSTED)); then
      report_add pricing FAIL 'Could not assemble the approximate price estimate.'
      COST_FILE=''
      return 1
    fi
  fi
  if ((PRICING_EXHAUSTED)); then
    report_add pricing UNKNOWN 'The shared 120-second pricing operation budget was exhausted; no subtotal is reported.'
  else
    report_add pricing UNKNOWN 'Approximate partial USD estimate only; the full deployment total remains UNKNOWN.'
  fi
  report_step 'Validate workload sizing and all excluded charges in the Azure pricing calculator before budgeting.'
  return 0
}
