# jq doubles are intentional: this is a partial planning estimate, not billing.
# Limit numeric representations before parsing so overflow/underflow cannot turn
# an unsupported nonzero rate into an apparently valid finite number or zero.
def supported_number_text:
  length <= 128 and
  ((ascii_downcase | split("e")[1] // "0" | tonumber) as $e |
    $e >= -100 and $e <= 100);

def nonnegative:
  (if type == "number" then .
   elif type == "string" and
     test("^-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?$") and
     supported_number_text then tonumber
   else error("Invalid or non-finite USD retail price or tier.")
   end) as $n |
  if ($n | isfinite) and $n >= 0 and $n <= 1e12 then $n
  else error("Invalid or non-finite USD retail price or tier.") end;

def price:
  if .currencyCode == "USD" then .retailPrice | nonnegative
  else error("The selected retail price is not in USD.") end;

def minimum:
  if has("tierMinimumUnits") then .tierMinimumUnits | nonnegative else 0 end;

def money:
  if type != "number" or (isfinite | not) or . < 0 or . > 1e12 then
    error("The approximate monthly amount is outside supported numeric limits.")
  else
    (. * 100 | round) as $cents |
    (($cents / 100 | floor | tostring) + "." +
      ("0" + ($cents % 100 | tostring) | .[-2:]))
  end;

def pg_shape($sku; $tier):
  (try ($sku | capture(
    "^Standard_(?<family>[DE])(?<cores>[1-9][0-9]{0,2})(?<suffix>[a-z]*)_v(?<version>[1-9][0-9]?)$"
  )) catch null) as $shape |
  if $shape == null then
    {error:"Unsupported PostgreSQL SKU: only mapped D/E vCore families are estimated."}
  elif ($shape.cores | tonumber) > 256 then
    {error:"Unsupported PostgreSQL vCore count."}
  elif $tier != (if $shape.family == "D" then "GeneralPurpose" else "MemoryOptimized" end) then
    {error:"The PostgreSQL SKU family does not match the selected tier."}
  else
    {cores:($shape.cores | tonumber),
     product:("Azure Database for PostgreSQL Flexible Server " +
       (if $shape.family == "D" then "General Purpose D" else "Memory Optimized E" end) +
       $shape.suffix + "v" + $shape.version + " Series Compute")}
  end;

def request($id; $service; $region; $extra):
  ("serviceName eq '" + $service + "' and priceType eq 'Consumption'" +
   (if $region == "" then "" else " and armRegionName eq '" + $region + "'" end) +
   $extra) as $filter |
  {id:$id, url:("https://prices.azure.com/api/retail/prices?api-version=2023-01-01-preview&currencyCode=%27USD%27&%24filter=" +
    ($filter | @uri))};

def meter($name; $source; $product; $sku; $meter; $unit; $region; $quantity; $tiered):
  {name:$name, source:$source, product:$product, sku:$sku, meter:$meter,
   unit:$unit, region:$region, quantity:$quantity, tiered:$tiered};

def make_plan:
  $ARGS.named as $args |
  $args.location as $region |
  # capture() produces no values on mismatch, so provide an explicit fallback.
  (pg_shape($args.sku; $args.tier) // {error:"Unsupported PostgreSQL SKU: only mapped D/E vCore families are estimated."}) as $pg |
  (if $region == "" then "Select an Azure application region; no prices were looked up."
   elif ($region | test("^[a-z0-9]+$") | not) then
     "Use an Azure region name such as westeurope; no prices were looked up."
   else null end) as $region_error |
  {region_error:$region_error,
   requests:(if $region_error != null then [] else [
     request("vm"; "Virtual Machines"; $region; " and armSkuName eq 'Standard_D8as_v5'"),
     request("aks"; "Azure Kubernetes Service"; $region; ""),
     request("blob"; "Storage"; $region; " and skuName eq 'Hot LRS' and meterName eq 'Hot LRS Data Stored'"),
     request("logs"; "Log Analytics"; $region; " and skuName eq 'Analytics Logs' and meterName eq 'Analytics Logs Data Ingestion'"),
     request("pgstorage"; "Azure Database for PostgreSQL"; $region; " and skuName eq 'Storage' and meterName eq 'Storage Data Stored'"),
     (if $pg.error == null then
       request("pgcompute"; "Azure Database for PostgreSQL"; $region; " and productName eq '" + $pg.product + "'")
      else empty end),
     request("acr"; "Container Registry"; "Global"; " and skuName eq 'Basic' and meterName eq 'Basic Registry Unit'")
   ] end),
   meters:[
     (meter("App node (" + $region + ")"; "vm"; "Virtual Machines Dasv5 Series"; null;
       "D8as v5"; "1 Hour"; $region; 730; false) + {arm_sku:"Standard_D8as_v5"}),
     meter("AKS Automatic hosted control plane"; "aks"; "Azure Kubernetes Service - Automatic"; null;
       "Automatic Hosted Control Plane"; "1 Hour"; $region; 730; false),
     meter("AKS Automatic general-purpose vCPU surcharge"; "aks"; "Azure Kubernetes Service - Automatic"; null;
       "Automatic General Purpose"; "1 Hour"; $region; (730 * 8); false),
     meter("Blob Hot LRS storage"; "blob"; "Blob Storage"; "Hot LRS";
       "Hot LRS Data Stored"; "1 GB/Month"; $region; 50; true),
     meter("Log Analytics ingestion"; "logs"; "Log Analytics"; "Analytics Logs";
       "Analytics Logs Data Ingestion"; "1 GB"; $region; 5; true),
     meter("PostgreSQL Flexible Server storage"; "pgstorage"; "Azure Database for PostgreSQL Flex Server Storage"; "Storage";
       "Storage Data Stored"; "1 GB/Month"; $region; 128; true),
     (meter("PostgreSQL compute"; "pgcompute"; $pg.product; null;
       "vCore"; "1 Hour"; $region; (($pg.cores // 0) * 730); false) +
       {unsupported:$pg.error}),
     meter("ACR Basic registry"; "acr"; "Container Registry"; "Basic";
       "Basic Registry Unit"; "1/Day"; "Global"; (365 / 12); false)
   ]};

def matches($m):
  .isPrimaryMeterRegion == true and .type == "Consumption" and
  .productName == $m.product and .meterName == $m.meter and
  .armRegionName == $m.region and .unitOfMeasure == $m.unit and
  ($m.sku == null or .skuName == $m.sku) and
  ($m.arm_sku == null or .armSkuName == $m.arm_sku);

def amount($m):
  [.[] | select(matches($m))] as $selected |
  if $m.tiered then
    ($selected | map({minimum:minimum, rate:price}) | sort_by(.minimum)) as $tiers |
    if ($tiers | length) == 0 or $tiers[0].minimum != 0 or
       ($tiers | map(.minimum) | unique | length) != ($tiers | length) then
      error("Could not identify unambiguous primary price tiers starting at zero.")
    else
      [range(0; $tiers | length) as $i |
        ([0, ([($tiers[$i + 1].minimum // $m.quantity), $m.quantity] | min) -
          $tiers[$i].minimum] | max) * $tiers[$i].rate] | add
    end
  elif ($selected | length) != 1 then
    error("Could not identify one unambiguous primary retail price with the expected unit.")
  elif ($selected[0] | minimum) != 0 then
    error("A tiered retail price cannot be used as a single hourly or daily rate.")
  else
    ($selected[0] | price) * $m.quantity
  end;

def estimate_item($m; $responses):
  ($responses | map(select(.id == $m.source)) | .[0]) as $response |
  try (
    if $m.unsupported != null then error($m.unsupported)
    elif $response == null then error("No retail price response is available.")
    elif $response.error != null then error($response.error)
    else
      ($response.items | amount($m)) as $amount |
      {name:$m.name, status:"PASS", monthly_usd:($amount | money),
       amount:$amount,
       detail:("Approximate retail rate × " + ($m.quantity | tostring) +
         " assumed monthly units; " + (if $m.tiered then "tiered pricing." else "zero-tier pricing." end))}
    end
  ) catch {name:$m.name, status:"UNKNOWN", detail:.};

def estimate:
  .[0] as $p | .[1:] as $responses |
  (if $p.region_error != null then
    [{name:"pricing", status:"UNKNOWN", detail:$p.region_error}]
   else [$p.meters[] | estimate_item(.; $responses)] end) as $items |
  ($items | map(select(.status == "PASS") | .amount)) as $amounts |
  {currency:"USD", approximate:true, retrieved_at:(now | todateiso8601),
   rounding_policy:"jq double arithmetic; nonnegative amounts rounded to nearest cent (half up) and displayed with two decimals. The subtotal rounds the sum of unrounded supported amounts.",
   assumptions:[
     "Approximate, partial pay-as-you-go USD planning estimate; not billing accuracy. Taxes and discounts excluded.",
     "One Linux Standard_D8as_v5 app node runs 730 hours/month; AKS surcharge assumes 8 vCPUs.",
     "50 GB hot LRS Blob data, 5 GB Log Analytics ingestion, 128 GB PostgreSQL storage.",
     "Selected supported PostgreSQL D/E compute runs 730 hours/month; ACR Basic uses 365/12 days/month.",
     "AKS Automatic system nodes are not billed to the customer; PostgreSQL backup allowance and ACR Basic included storage assumed sufficient."
   ],
   items:($items | map(del(.amount))), total_status:"UNKNOWN",
   exclusions:[
     "ACR storage/build usage beyond Basic allowances; Key Vault operations.",
     "Gateway, load balancer, public IP, private DNS queries, disks and network data transfer.",
     "Additional AKS user nodes or transient surge nodes; actual workload sizing is not verified.",
     "Backup consumption above the included allowance.",
     "AI deployment and token usage; model compatibility and usage are not verified."
   ]} +
  (if ($amounts | length) == 0 then {} else
     try {partial_subtotal_usd:($amounts | add | money)}
     catch {subtotal_detail:"The partial subtotal exceeds supported numeric limits."}
   end);

if $ARGS.named.mode == "plan" then make_plan
elif $ARGS.named.mode == "budget" then
  . as $p |
  ([$p] + [$p.requests[] |
    {id:.id, items:[],
     error:"The shared 120-second pricing operation budget was exhausted before estimate assembly; no further prices were requested and completed responses are not included."}
  ]) | estimate
elif $ARGS.named.mode == "page" then
  . as $raw |
  # Exclude JSON strings before inspecting numeric tokens, including digits in
  # product names/URLs. The API's ordinary decimal representations fit easily.
  ($raw | gsub("\"([^\"\\\\]|\\\\.)*\""; "\"\"")) as $tokens |
  if all($tokens | scan("-?(?:0|[1-9][0-9]*)(?:\\.[0-9]+)?(?:[eE][+-]?[0-9]+)?");
      supported_number_text) then
    ($raw | fromjson) |
    if type == "object" and (.Items | type) == "array" and
       all(.Items[]; type == "object") and
       (.NextPageLink == null or
         ((.NextPageLink | type) == "string" and (.NextPageLink | length) > 0)) then
      {items:.Items, next:(.NextPageLink // null)}
    else error("Unexpected retail price response.") end
  else error("Unsupported retail price numeric representation.") end
elif $ARGS.named.mode == "estimate" then estimate
else error("Unsupported pricing operation.") end
