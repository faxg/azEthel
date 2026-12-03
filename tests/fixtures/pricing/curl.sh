#!/usr/bin/env bash
set -euo pipefail

[[ $1 == -q ]]
body='' headers='' url='' limit='' redirects='' connect='' duration='' protocol='' redirect_protocol=''
while (($#)); do
  case "$1" in
    --output) body=$2; shift ;;
    --dump-header) headers=$2; shift ;;
    --url) url=$2; shift ;;
    --max-filesize) limit=$2; shift ;;
    --max-redirs) redirects=$2; shift ;;
    --connect-timeout) connect=$2; shift ;;
    --max-time) duration=$2; shift ;;
    --proto) protocol=$2; shift ;;
    --proto-redir) redirect_protocol=$2; shift ;;
    --write-out) [[ $2 == '%{http_code}' ]]; shift ;;
    -L|--location|--location-trusted) exit 91 ;;
  esac
  shift
done
[[ -n $url && -n $body && -n $headers ]]
[[ $limit == 8388608 && $redirects == 0 ]]
[[ $protocol == '=https' && $redirect_protocol == '=https' ]]
((duration > 0 && duration <= 20))
((connect == (duration < 5 ? duration : 5)))
printf '%s\n' "$url" >>"$PRICING_LOG"
if [[ -n ${PRICING_LIMIT_LOG:-} ]]; then
  printf '%s %s\n' "$duration" "$connect" >>"$PRICING_LIMIT_LOG"
fi
printf 'curl fixture\n' >>"$TOOL_LOG"
printf 'HTTP/1.1 200 OK\r\n\r\n' >"$headers"
status=200
case "${PRICING_SCENARIO:-happy}" in
  happy) cp "$PRICING_FIXTURES/retail.json" "$body" ;;
  paginated)
    if [[ $url == *page=2 ]]; then
      jq '.Items = .Items[5:]' "$PRICING_FIXTURES/retail.json" >"$body"
    else
      jq '.Items = .Items[:5] | .NextPageLink = "https://prices.azure.com/api/retail/prices?page=2"' \
        "$PRICING_FIXTURES/retail.json" >"$body"
    fi
    ;;
  redirect)
    if [[ $url == *redirected=1 ]]; then
      cp "$PRICING_FIXTURES/retail.json" "$body"
    else
      printf '' >"$body"
      printf 'HTTP/1.1 302 Found\r\nlOcAtIoN: https://prices.azure.com/api/retail/prices?redirected=1\r\n\r\n' >"$headers"
      status=302
    fi
    ;;
  bad-pagination)
    jq -nc --arg link "$PRICING_BAD_URL" '{Items:[],NextPageLink:$link}' >"$body"
    ;;
  bad-redirect)
    printf '' >"$body"
    printf 'HTTP/1.1 307 Redirect\r\nLocation: %s\r\n\r\n' "$PRICING_BAD_URL" >"$headers"
    status=307
    ;;
  redirect-loop)
    printf '' >"$body"
    printf 'HTTP/1.1 302 Found\r\nLocation: https://prices.azure.com/api/retail/prices?cycle=1\r\n\r\n' >"$headers"
    status=302
    ;;
  too-many-pages)
    n=${url##*page=}
    [[ $n =~ ^[0-9]+$ ]] || n=0
    printf '{"Items":[],"NextPageLink":"https://prices.azure.com/api/retail/prices?page=%s"}\n' "$((n + 1))" >"$body"
    ;;
  too-many-redirects)
    n=${url##*redirect=}
    [[ $n =~ ^[0-9]+$ ]] || n=0
    printf '' >"$body"
    printf 'HTTP/1.1 302 Found\r\nLocation: https://prices.azure.com/api/retail/prices?redirect=%s\r\n\r\n' "$((n + 1))" >"$headers"
    status=302
    ;;
  oversize) head -c 8388609 /dev/zero >"$body" ;;
  invalid-body) printf '%s\n' "$PRICING_BODY" >"$body" ;;
  http-error)
    printf 'sensitive-fixture-token\n' >"$body"
    status=503
    ;;
  failure)
    printf 'sensitive-fixture-token https://untrusted.invalid/private\n' >&2
    exit 7
    ;;
  only-vm)
    jq --argjson rate "$PRICING_RATE" \
      '.Items = [.Items[0] | .retailPrice = $rate]' "$PRICING_FIXTURES/retail.json" >"$body"
    ;;
  vm-field)
    jq --arg field "$PRICING_FIELD" --argjson value "$PRICING_VALUE" \
      '.Items[0][$field] = $value' "$PRICING_FIXTURES/retail.json" >"$body"
    ;;
  pg-product)
    jq --arg product "$PRICING_POSTGRES_PRODUCT" \
      '(.Items[] | select(.meterName == "vCore") | .productName) = $product' \
      "$PRICING_FIXTURES/retail.json" >"$body"
    ;;
  pg-live)
    if [[ $url == *productName* ]]; then
      cp "${PRICING_POSTGRES_FIXTURE:-$PRICING_FIXTURES/postgres-dsv3.json}" "$body"
    else
      cp "$PRICING_FIXTURES/retail.json" "$body"
    fi
    ;;
  duplicate)
    jq '.Items += [.Items[0]]' "$PRICING_FIXTURES/retail.json" >"$body"
    ;;
  tiered)
    jq '(.Items[] | select(.productName == "Log Analytics") | .tierMinimumUnits) = 0 |
      .Items += [(.Items[] | select(.productName == "Log Analytics") |
        .tierMinimumUnits = 3 | .retailPrice = 1)]' "$PRICING_FIXTURES/retail.json" >"$body"
    ;;
  duplicate-tier)
    jq '.Items += [(.Items[] | select(.productName == "Log Analytics"))]' \
      "$PRICING_FIXTURES/retail.json" >"$body"
    ;;
  *) exit 92 ;;
esac
if [[ -n ${PRICING_CLOCK_FILE:-} ]]; then
  read -r clock <"$PRICING_CLOCK_FILE"
  printf '%s\n' "$((clock + PRICING_CLOCK_STEP))" >"$PRICING_CLOCK_FILE"
fi
printf '%s' "$status"
