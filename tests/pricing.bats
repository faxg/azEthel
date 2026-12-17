#!/usr/bin/env bats

load test_helper

setup() {
  setup_cli
  export AZD_VALUES=$'AZURE_LOCATION="westeurope"\nPOSTGRES_SKU_NAME="Standard_B2s"\nPOSTGRES_SKU_TIER="Burstable"'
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
    .cost.currency == "USD" and .cost.partial_subtotal_usd == "445.20" and
    .cost.total_status == "UNKNOWN" and (.cost.exclusions | length) == 5 and
    (.cost.items | length) == 8 and
    (.cost.assumptions | any(contains("Standard_D2as_v6"))) and
    (.cost.assumptions | any(contains("hosted system nodes"))) and
    (.cost.exclusions | any(contains("system-surge nodes for add-ons or upgrades"))) and
    all(.cost.items[]; .status == "PASS" and (.monthly_usd | test("^[0-9]+\\.[0-9]{2}$"))) and
    (.cost.items[] | select(.name == "ACR Basic registry") | .monthly_usd == "7.60") and
    (.cost.items[] | select(.name == "PostgreSQL compute") | .monthly_usd == "29.20") and
    (.cost.items[] | select(.name | startswith("App node")) | .monthly_usd == "306.60")' <<<"$output"
  [ "$(wc -l <"$PRICING_LOG")" -eq 7 ]
  grep -Fq 'armSkuName%20eq%20%27Standard_D2as_v6%27' "$PRICING_LOG"
  run "$CLI" estimate
  [ "$status" -eq 0 ]
  [[ "$output" == *'ACR Basic registry: $7.60/month'*'PARTIAL SUBTOTAL of priced items: $445.20/month'*'TOTAL UNKNOWN'* &&
     "$output" != *'Price lookup time:'* && "$output" != *'Effective settings'* ]]
  run "$CLI" estimate --verbose
  [ "$status" -eq 0 ]
  [[ "$output" == *'Effective settings'*'Price lookup time:'*'PARTIAL SUBTOTAL'*'TOTAL UNKNOWN'* ]]
}

@test "estimate emits descriptive progress without changing JSON output" {
  run --separate-stderr env AZETHEL_TUI_SOCKET=fixture "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.command == "estimate" and .cost.approximate' <<<"$output"
  [[ "$stderr" == *$'AZETHEL_PROGRESS\tPreparing price estimate'* &&
     "$stderr" == *$'AZETHEL_PROGRESS\tRetrieving Azure retail prices'* &&
     "$stderr" == *$'AZETHEL_PROGRESS\tCalculating price estimate'* ]]
}

@test "pricing rules validate rates and meter metadata without repeated CLI runs" {
  jq -n -L "$TEST_ROOT/scripts/filters" --arg mode plan --arg location westeurope --arg sku Standard_D2s_v3 \
    --arg tier GeneralPurpose -f "$TEST_ROOT/scripts/filters/prices.jq" >"$BATS_TEST_TMPDIR/plan.json"
  jq -nc --slurpfile plan "$BATS_TEST_TMPDIR/plan.json" \
    --slurpfile fixture "$PRICING_FIXTURES/retail.json" '
    $fixture[0].Items[0] as $vm |
    [
      ($vm | .retailPrice = 0.0125),
      ($vm | .retailPrice = 0.123456789012345678901),
      ($vm | .retailPrice = 0),
      ($vm | .retailPrice = null), ($vm | .retailPrice = -1),
      ($vm | .retailPrice = "NaN"), ($vm | .retailPrice = "Infinity"),
      ($vm | .retailPrice = "-Infinity"), ($vm | .retailPrice = "1e-999"),
      ($vm | .retailPrice = "no-price"), ($vm | .retailPrice = true),
      ($vm | .retailPrice = {}), ($vm | del(.retailPrice)),
      ($vm | .currencyCode = "EUR"), ($vm | .unitOfMeasure = "1 Day"),
      ($vm | .isPrimaryMeterRegion = false), ($vm | .type = "Reservation"),
      ($vm | .armRegionName = "eastus"), ($vm | .armSkuName = "Standard_D8as_v5"),
      ($vm | .tierMinimumUnits = 1)
    ][] | [$plan[0], {id:"vm", items:[.], error:null}]' >"$BATS_TEST_TMPDIR/price-cases.jsonl"
  run jq -c -L "$TEST_ROOT/scripts/filters" --arg mode estimate -f "$TEST_ROOT/scripts/filters/prices.jq" "$BATS_TEST_TMPDIR/price-cases.jsonl"
  [ "$status" -eq 0 ]
  jq -se '
    length == 20 and
    ([.[0:3][] | .partial_subtotal_usd] == ["9.13", "90.12", "0.00"]) and
    all(.[0:3][]; .items[0].status == "PASS" and
      .items[0].monthly_usd == .partial_subtotal_usd and .total_status == "UNKNOWN") and
    all(.[3:][]; .items[0].status == "UNKNOWN" and
      (.items[0] | has("monthly_usd") | not) and (has("partial_subtotal_usd") | not))' <<<"$output"
}

@test "shared sizing and Azure SKUs drive pricing requests and quantities" {
  jq '.data.APP_NODE_VM_SKU="Standard_D16as_v5" | .data.APP_NODE_VCPUS="16" |
    .data.APP_NODE_REPLICAS="2" | .data.APP_NODE_RETAIL_PRODUCT="Virtual Machines Dasv5 Series" |
    .data.APP_NODE_RETAIL_METER="D16as v5" | .data.POSTGRES_STORAGE_GB="256" |
    .data.ACR_SKU_NAME="Premium" | .data.STORAGE_SKU_NAME="Standard_ZRS" |
    .data.STORAGE_ACCESS_TIER="Cool"' \
    "$TEST_ROOT/config/settings.json" >"$TEST_ROOT/config/settings.next"
  mv "$TEST_ROOT/config/settings.next" "$TEST_ROOT/config/settings.json"
  run jq -n -L "$TEST_ROOT/scripts/filters" --arg mode plan --arg location westeurope \
    --arg sku Standard_D2s_v3 --arg tier GeneralPurpose -f "$TEST_ROOT/scripts/filters/prices.jq"
  [ "$status" -eq 0 ]
  jq -e '(.requests[] | select(.id == "vm") | .url | contains("Standard_D16as_v5")) and
    (.meters[] | select(.source == "vm") |
      .product == "Virtual Machines Dasv5 Series" and .meter == "D16as v5" and
      .arm_sku == "Standard_D16as_v5" and .quantity == 1460) and
    (.meters[] | select(.meter == "Automatic General Purpose") | .quantity == 23360) and
    (.meters[] | select(.source == "pgstorage") | .quantity == 256) and
    (.requests[] | select(.id == "acr") | .url | contains("Premium%20Registry%20Unit")) and
    (.requests[] | select(.id == "blob") | .url | contains("Cool%20ZRS%20Data%20Stored")) and
    (.meters[] | select(.source == "acr") | .sku == "Premium" and .meter == "Premium Registry Unit") and
    (.meters[] | select(.source == "blob") | .sku == "Cool ZRS" and .meter == "Cool ZRS Data Stored")' <<<"$output"
}

@test "Switzerland North app node pricing remains UNKNOWN without a primary on-demand meter" {
  jq -n -L "$TEST_ROOT/scripts/filters" --arg mode plan --arg location switzerlandnorth --arg sku Standard_D2s_v3 \
    --arg tier GeneralPurpose -f "$TEST_ROOT/scripts/filters/prices.jq" >"$BATS_TEST_TMPDIR/swiss-plan.json"
  jq -nc --slurpfile plan "$BATS_TEST_TMPDIR/swiss-plan.json" \
    --slurpfile fixture "$PRICING_FIXTURES/retail.json" '
    [$plan[0], {id:"vm", error:null,
      items:($fixture[0].Items[:3] | map(.armRegionName = "switzerlandnorth" |
        .isPrimaryMeterRegion = (.skuName | endswith(" Spot"))))}]' >"$BATS_TEST_TMPDIR/swiss-prices.json"
  run jq -L "$TEST_ROOT/scripts/filters" --arg mode estimate -f "$TEST_ROOT/scripts/filters/prices.jq" "$BATS_TEST_TMPDIR/swiss-prices.json"
  [ "$status" -eq 0 ]
  jq -e '.items[0].name == "App node (switzerlandnorth)" and .items[0].status == "UNKNOWN" and
    (.items[0].detail | contains("primary")) and (.items[0] | has("monthly_usd") | not) and
    (has("partial_subtotal_usd") | not)' <<<"$output"
}

@test "retail page rules reject malformed shapes and unsafe numbers" {
  local body
  for body in 'not JSON' '{"Items":null}' '{"Items":[null]}' '{"Items":[42]}' \
    '{"Items":[],"NextPageLink":""}' '{"Items":[],"NextPageLink":17}' \
    '{"Items":[{"retailPrice":1e999}]}' '{"Items":[{"retailPrice":1e-999}]}'; do
    run jq -Rsc -L "$TEST_ROOT/scripts/filters" --arg mode page -f "$TEST_ROOT/scripts/filters/prices.jq" <<<"$body"
    [ "$status" -ne 0 ]
  done
}

@test "[heavy] estimate follows trusted pagination and validated redirects" {
  local scenario
  for scenario in paginated redirect; do
    export PRICING_SCENARIO=$scenario
    : >"$PRICING_LOG"
    run "$CLI" estimate --output json
    [ "$status" -eq 0 ]
    jq -e '.cost.partial_subtotal_usd == "445.20" and all(.cost.items[]; .status == "PASS")' <<<"$output"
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

@test "[heavy] estimate reports malformed pages and invalid rates as UNKNOWN" {
  export PRICING_SCENARIO=invalid-body
  export PRICING_BODY='{"Items":null}'
  run "$CLI" estimate --output json
  assert_all_unknown
  export PRICING_SCENARIO=only-vm
  export PRICING_RATE=null
  run "$CLI" estimate --output json
  assert_all_unknown
}

@test "[heavy] estimate rejects ambiguous meters and duplicate tiers, but calculates progressive tiers" {
  export PRICING_SCENARIO=duplicate
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "138.60" and
    (.cost.items[] | select(.name | startswith("App node")) | .status == "UNKNOWN")' <<<"$output"

  export PRICING_SCENARIO=tiered
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "443.20" and
    (.cost.items[] | select(.name == "Log Analytics ingestion") | .monthly_usd == "8.00")' <<<"$output"

  export PRICING_SCENARIO=duplicate-tier
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "435.20" and
    (.cost.items[] | select(.name == "Log Analytics ingestion") |
      .status == "UNKNOWN" and (has("monthly_usd") | not))' <<<"$output"
}

@test "[heavy] estimate skips all lookups without a valid region and leaves unsupported PostgreSQL UNKNOWN" {
  export AZD_VALUES='AZURE_LOCATION="west europe"'
  run "$CLI" estimate --output json
  assert_all_unknown
  [ ! -e "$PRICING_LOG" ]

  export AZD_VALUES=$'AZURE_LOCATION="westeurope"\nPOSTGRES_SKU_NAME="Standard_B2as_v2"\nPOSTGRES_SKU_TIER="Burstable"'
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "416.00" and
    (.cost.items[] | select(.name == "PostgreSQL compute") |
      .status == "UNKNOWN" and (.detail | contains("Unsupported PostgreSQL")))' <<<"$output"
  [ "$(wc -l <"$PRICING_LOG")" -eq 6 ]
}

@test "[heavy] estimate maps PostgreSQL Burstable BS, D GeneralPurpose and E MemoryOptimized without tier substitution" {
  export AZD_VALUES=$'AZURE_LOCATION="westeurope"\nPOSTGRES_SKU_NAME="Standard_B1ms"\nPOSTGRES_SKU_TIER="Burstable"'
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "430.60" and
    (.cost.items[] | select(.name == "PostgreSQL compute") |
      .status == "PASS" and .monthly_usd == "14.60")' <<<"$output"

  export AZD_VALUES=$'AZURE_LOCATION="westeurope"\nPOSTGRES_SKU_NAME="Standard_B2ms"\nPOSTGRES_SKU_TIER="Burstable"'
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "474.40" and
    (.cost.items[] | select(.name == "PostgreSQL compute") |
      .status == "PASS" and .monthly_usd == "58.40")' <<<"$output"

  export AZD_VALUES=$'AZURE_LOCATION="westeurope"\nPOSTGRES_SKU_NAME="Standard_B2s"\nPOSTGRES_SKU_TIER="GeneralPurpose"'
  : >"$PRICING_LOG"
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "416.00" and
    (.cost.items[] | select(.name == "PostgreSQL compute") |
      .status == "UNKNOWN" and (.detail | contains("does not match")))' <<<"$output"
  [ "$(wc -l <"$PRICING_LOG")" -eq 6 ]

  export AZD_VALUES=$'AZURE_LOCATION="westeurope"\nPOSTGRES_SKU_NAME="Standard_E4ds_v4"\nPOSTGRES_SKU_TIER="MemoryOptimized"'
  export PRICING_SCENARIO=pg-product
  export PRICING_POSTGRES_PRODUCT='Azure Database for PostgreSQL Flexible Server Memory Optimized Edsv4 Series Compute'
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "562.00" and
    (.cost.items[] | select(.name == "PostgreSQL compute") |
      .status == "PASS" and .monthly_usd == "146.00")' <<<"$output"

  export AZD_VALUES=$'AZURE_LOCATION="westeurope"\nPOSTGRES_SKU_NAME="Standard_D2s_v3"\nPOSTGRES_SKU_TIER="MemoryOptimized"'
  : >"$PRICING_LOG"
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "416.00" and
    (.cost.items[] | select(.name == "PostgreSQL compute") |
      .status == "UNKNOWN" and (.detail | contains("does not match")))' <<<"$output"
  [ "$(wc -l <"$PRICING_LOG")" -eq 6 ]
}

@test "[heavy] estimate uses the observed PostgreSQL Flexible compute product while rejecting genuine primary ambiguity" {
  export AZD_VALUES=$'AZURE_LOCATION="westeurope"\nPOSTGRES_SKU_NAME="Standard_D2s_v3"\nPOSTGRES_SKU_TIER="GeneralPurpose"'
  export PRICING_SCENARIO=pg-live
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "564.19" and
    (.cost.items[] | select(.name == "PostgreSQL compute") |
      .status == "PASS" and .monthly_usd == "148.19")' <<<"$output"
  grep -Fq 'productName%20eq%20%27Azure%20Database%20for%20PostgreSQL%20Flexible%20Server%20General%20Purpose%20Dsv3%20Series%20Compute%27' "$PRICING_LOG"

  export PRICING_POSTGRES_FIXTURE="$BATS_TEST_TMPDIR/postgres-ambiguous.json"
  jq '.Items += [.Items[0]]' "$PRICING_FIXTURES/postgres-dsv3.json" >"$PRICING_POSTGRES_FIXTURE"
  run "$CLI" estimate --output json
  [ "$status" -eq 0 ]
  jq -e '.cost.partial_subtotal_usd == "416.00" and
    (.cost.items[] | select(.name == "PostgreSQL compute") |
      .status == "UNKNOWN" and (has("monthly_usd") | not))' <<<"$output"
}
