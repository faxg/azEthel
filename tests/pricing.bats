#!/usr/bin/env bats

load test_helper

setup() {
  setup_cli
  export AZD_VALUES=$'AZURE_LOCATION="westeurope"\nPOSTGRES_SKU_NAME="Standard_D2s_v3"\nPOSTGRES_SKU_TIER="GeneralPurpose"'
  export PRICING_FIXTURES="$REPO_ROOT/tests/fixtures/pricing"
  export PRICING_LOG="$BATS_TEST_TMPDIR/pricing-urls"
  export PRICING_SCENARIO=happy
  cp "$PRICING_FIXTURES/curl.sh" "$TOOLS/curl"
  chmod +x "$TOOLS/curl"
}

assert_all_unknown() {
  [ "$status" -eq 0 ]
  jq -e '.cost.approximate == true and .cost.total_status == "UNKNOWN" and
    (.cost | has("partial_subtotal_usd") | not) and
    all(.cost.items[]; .status == "UNKNOWN" and (has("monthly_usd") | not))' <<<"$output"
  [[ $output != *sensitive-fixture-token* ]]
  [[ $output != *untrusted.invalid* ]]
}

@test "estimate calculates explicitly approximate partial USD amounts, never a deployment total" {
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.command == "estimate" and .cost.approximate == true and
    .cost.currency == "USD" and .cost.partial_subtotal_usd == "542.40" and
    .cost.total_status == "UNKNOWN" and (.cost.exclusions | length) == 5 and
    (.cost.items | length) == 8 and
    all(.cost.items[]; .status == "PASS" and (.monthly_usd | test("^[0-9]+\\.[0-9]{2}$"))) and
    (.cost.items[] | select(.name == "ACR Basic registry") | .monthly_usd == "7.60") and
    (.cost.items[] | select(.name | startswith("App node")) | .monthly_usd == "306.60")' <<<"$output"
  [ "$(wc -l <"$PRICING_LOG")" -eq 7 ]
}

@test "[heavy] estimate follows trusted pagination and validated redirects" {
  local scenario
  for scenario in paginated redirect; do
    export PRICING_SCENARIO=$scenario
    : >"$PRICING_LOG"
    run "$CLI" estimate --output json
    [ "$status" -eq 0 ]
    jq -e '.cost.partial_subtotal_usd == "542.40" and all(.cost.items[]; .status == "PASS")' <<<"$output"
    [ "$(wc -l <"$PRICING_LOG")" -eq 14 ]
  done
}

use_pricing_clock() {
  export PRICING_CLOCK_FILE="$BATS_TEST_TMPDIR/pricing-clock"
  export PRICING_LIMIT_LOG="$BATS_TEST_TMPDIR/pricing-limits"
  printf '0\n' >"$PRICING_CLOCK_FILE"
  cat >>"$TEST_ROOT/scripts/commands/estimate.sh" <<'STUB'
pricing_clock() {
  read -r PRICING_NOW <"$PRICING_CLOCK_FILE"
}
STUB
}

@test "estimate shares one 120-second deadline across all service lookups" {
  use_pricing_clock
  export PRICING_CLOCK_STEP=20
  run "$CLI" estimate --output json
  assert_all_unknown
  [ "$(wc -l <"$PRICING_LOG")" -eq 6 ]
  [[ $output == *'120-second pricing operation budget'* ]]
  [[ $output == *'completed responses are not included'* ]]
}

@test "estimate caps request and connect timeouts by the shared remaining budget" {
  use_pricing_clock
  export PRICING_CLOCK_STEP=119
  run "$CLI" estimate --output json
  assert_all_unknown
  [ "$(wc -l <"$PRICING_LOG")" -eq 2 ]
  [ "$(cat "$PRICING_LIMIT_LOG")" = $'20 5\n1 1' ]
}

@test "[heavy] estimate does not reset its operation deadline for pagination or redirects" {
  use_pricing_clock
  export PRICING_CLOCK_STEP=60
  local scenario
  for scenario in paginated redirect; do
    export PRICING_SCENARIO=$scenario
    printf '0\n' >"$PRICING_CLOCK_FILE"
    : >"$PRICING_LOG"
    run "$CLI" estimate --output json
    assert_all_unknown
    [ "$(wc -l <"$PRICING_LOG")" -eq 2 ]
    [[ $output == *'120-second pricing operation budget'* ]]
  done
}

@test "[heavy] estimate keeps a valid UNKNOWN report if its deadline expires during final serialization" {
  use_pricing_clock
  export PRICING_CLOCK_STEP=0
  export PRICING_REAL_JQ
  PRICING_REAL_JQ=$(command -v jq)
  cat >"$TOOLS/jq" <<'STUB'
#!/usr/bin/env bash
"$PRICING_REAL_JQ" "$@"
status=$?
if [[ " $* " == *' --arg mode estimate '* ]]; then
  printf '120\n' >"$PRICING_CLOCK_FILE"
fi
exit "$status"
STUB
  chmod +x "$TOOLS/jq"
  run "$CLI" estimate --output json
  assert_all_unknown
  [ "$(wc -l <"$PRICING_LOG")" -eq 7 ]
  [[ $output == *'completed responses are not included'* ]]
}

@test "[heavy] estimate rejects off-host, non-HTTPS, userinfo, ports and relative HTTP links before following" {
  local scenario link
  for scenario in bad-pagination bad-redirect; do
    export PRICING_SCENARIO=$scenario
    for link in 'https://untrusted.invalid/next' 'http://prices.azure.com/next' \
      'https://prices.azure.com:443/next' 'https://user@prices.azure.com/next' \
      'https://prices.azure.com.evil.invalid/next' 'https://prices.azure.com\@evil.invalid/next' \
      '/api/retail/prices?page=2'; do
      export PRICING_BAD_URL=$link
      : >"$PRICING_LOG"
      run "$CLI" estimate --output json
      assert_all_unknown
      [ "$(wc -l <"$PRICING_LOG")" -eq 7 ]
    done
  done
}

@test "[heavy] estimate bounds pagination to 20 pages and redirect chains to five hops" {
  export PRICING_SCENARIO=too-many-pages
  run "$CLI" estimate --output json
  assert_all_unknown
  [ "$(wc -l <"$PRICING_LOG")" -eq 140 ]
  [[ $output == *'20 page'* ]]

  export PRICING_SCENARIO=too-many-redirects
  : >"$PRICING_LOG"
  run "$CLI" estimate --output json
  assert_all_unknown
  [ "$(wc -l <"$PRICING_LOG")" -eq 42 ]
  [[ $output == *'redirect limit'* ]]
}

@test "[heavy] estimate detects repeated links and enforces the body size limit" {
  export PRICING_SCENARIO=redirect-loop
  run "$CLI" estimate --output json
  assert_all_unknown
  [ "$(wc -l <"$PRICING_LOG")" -eq 14 ]
  [[ $output == *'repeated pagination or redirect'* ]]

  export PRICING_SCENARIO=oversize
  run "$CLI" estimate --output json
  assert_all_unknown
  [[ $output == *'size limit'* ]]
}

@test "[heavy] estimate treats HTTP and tool failures as sanitized UNKNOWN prices rather than zero" {
  local scenario
  for scenario in http-error failure; do
    export PRICING_SCENARIO=$scenario
    run "$CLI" estimate --output json
    assert_all_unknown
  done
  [[ $output != *RUN_ERROR* ]]
}

@test "[heavy] estimate rejects malformed response shapes and unsafe numeric representations" {
  export PRICING_SCENARIO=invalid-body
  local body
  for body in 'not JSON' '{"Items":null}' '{"Items":[null]}' '{"Items":[42]}' \
    '{"Items":[],"NextPageLink":""}' '{"Items":[],"NextPageLink":17}' \
    '{"Items":[{"retailPrice":1e999}]}' '{"Items":[{"retailPrice":1e-999}]}' ; do
    export PRICING_BODY=$body
    run "$CLI" estimate --output json
    assert_all_unknown
  done
}

@test "[heavy] estimate displays nearest-cent approximate results and retains genuine free meters" {
  export PRICING_SCENARIO=only-vm
  local example rate expected
  for example in '0.0125 9.13' '0.123456789012345678901 90.12' '0 0.00'; do
    read -r rate expected <<<"$example"
    export PRICING_RATE=$rate
    run "$CLI" estimate --output json
    [ "$status" -eq 0 ]
    jq -e --arg expected "$expected" '.cost.partial_subtotal_usd == $expected and
      (.cost.items[] | select(.name | startswith("App node")) |
        .status == "PASS" and .monthly_usd == $expected) and
      .cost.total_status == "UNKNOWN"' <<<"$output"
  done
}

@test "[heavy] estimate never prices null, negative, nonfinite, missing or malformed rates as zero" {
  export PRICING_SCENARIO=only-vm
  local value
  for value in null -1 '"NaN"' '"Infinity"' '"-Infinity"' '"1e-999"' '"no-price"' true '{}'; do
    export PRICING_RATE=$value
    run "$CLI" estimate --output json
    assert_all_unknown
  done
}

@test "[heavy] estimate validates currency, units, primary flags, region and zero-tier hourly rates" {
  export PRICING_SCENARIO=vm-field
  local example
  for example in 'currencyCode "EUR"' 'unitOfMeasure "1 Day"' 'isPrimaryMeterRegion false' \
    'type "Reservation"' 'armRegionName "eastus"' 'armSkuName "Standard_D4as_v5"' \
    'tierMinimumUnits 1' 'retailPrice null'; do
    read -r PRICING_FIELD PRICING_VALUE <<<"$example"
    export PRICING_FIELD PRICING_VALUE
    run "$CLI" estimate --output json
    [ "$status" -eq 0 ]
    jq -e '.cost.partial_subtotal_usd == "235.80" and
      (.cost.items[] | select(.name | startswith("App node")) |
        .status == "UNKNOWN" and (has("monthly_usd") | not))' <<<"$output"
  done
}

@test "[heavy] estimate rejects ambiguous meters and duplicate tiers, but calculates progressive tiers" {
  export PRICING_SCENARIO=duplicate
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "235.80" and
    (.cost.items[] | select(.name | startswith("App node")) | .status == "UNKNOWN")' <<<"$output"

  export PRICING_SCENARIO=tiered
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "540.40" and
    (.cost.items[] | select(.name == "Log Analytics ingestion") | .monthly_usd == "8.00")' <<<"$output"

  export PRICING_SCENARIO=duplicate-tier
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "532.40" and
    (.cost.items[] | select(.name == "Log Analytics ingestion") |
      .status == "UNKNOWN" and (has("monthly_usd") | not))' <<<"$output"
}

@test "[heavy] estimate skips all lookups without a valid region and leaves unsupported PostgreSQL UNKNOWN" {
  export AZD_VALUES='AZURE_LOCATION="west europe"'
  run "$CLI" estimate --output json
  assert_all_unknown
  [ ! -e "$PRICING_LOG" ]

  export AZD_VALUES=$'AZURE_LOCATION="westeurope"\nPOSTGRES_SKU_NAME="Standard_B1ms"\nPOSTGRES_SKU_TIER="Burstable"'
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "469.40" and
    (.cost.items[] | select(.name == "PostgreSQL compute") |
      .status == "UNKNOWN" and (.detail | contains("Unsupported PostgreSQL")))' <<<"$output"
  [ "$(wc -l <"$PRICING_LOG")" -eq 6 ]
}

@test "[heavy] estimate maps PostgreSQL D to GeneralPurpose and E to MemoryOptimized without tier substitution" {
  export AZD_VALUES=$'AZURE_LOCATION="westeurope"\nPOSTGRES_SKU_NAME="Standard_E4ds_v4"\nPOSTGRES_SKU_TIER="MemoryOptimized"'
  export PRICING_SCENARIO=pg-product
  export PRICING_POSTGRES_PRODUCT='Azure Database for PostgreSQL Flexible Server Memory Optimized Edsv4 Series Compute'
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "615.40" and
    (.cost.items[] | select(.name == "PostgreSQL compute") |
      .status == "PASS" and .monthly_usd == "146.00")' <<<"$output"

  export AZD_VALUES=$'AZURE_LOCATION="westeurope"\nPOSTGRES_SKU_NAME="Standard_D2s_v3"\nPOSTGRES_SKU_TIER="MemoryOptimized"'
  : >"$PRICING_LOG"
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "469.40" and
    (.cost.items[] | select(.name == "PostgreSQL compute") |
      .status == "UNKNOWN" and (.detail | contains("does not match")))' <<<"$output"
  [ "$(wc -l <"$PRICING_LOG")" -eq 6 ]
}

@test "[heavy] estimate uses the observed PostgreSQL Flexible compute product while rejecting genuine primary ambiguity" {
  export PRICING_SCENARIO=pg-live
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "617.59" and
    (.cost.items[] | select(.name == "PostgreSQL compute") |
      .status == "PASS" and .monthly_usd == "148.19")' <<<"$output"
  grep -Fq "productName%20eq%20'Azure%20Database%20for%20PostgreSQL%20Flexible%20Server%20General%20Purpose%20Dsv3%20Series%20Compute'" "$PRICING_LOG"

  export PRICING_POSTGRES_FIXTURE="$BATS_TEST_TMPDIR/postgres-ambiguous.json"
  jq '.Items += [.Items[0]]' "$PRICING_FIXTURES/postgres-dsv3.json" >"$PRICING_POSTGRES_FIXTURE"
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "469.40" and
    (.cost.items[] | select(.name == "PostgreSQL compute") |
      .status == "UNKNOWN" and (has("monthly_usd") | not))' <<<"$output"
}
