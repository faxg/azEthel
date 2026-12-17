include "configuration";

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
  ((try ($sku | capture(
    "^Standard_(?<family>[DE])(?<cores>[1-9][0-9]{0,2})(?<suffix>[a-z]*)_v(?<version>[1-9][0-9]?)$"
  )) catch null) // null) as $de |
  ((try ($sku | capture(
    "^Standard_B(?<size>1ms|2s|2ms|4ms|8ms|12ms|16ms|20ms)$"
  )) catch null) // null) as $bs |
  if $de != null then
    if ($de.cores | tonumber) > 256 then
      {error:"Unsupported PostgreSQL vCore count."}
    elif $tier != (if $de.family == "D" then "GeneralPurpose" else "MemoryOptimized" end) then
      {error:"The PostgreSQL SKU family does not match the selected tier."}
    else
      {quantity:(($de.cores | tonumber) * 730),
       sku:null,
       meter:"vCore",
       product:("Azure Database for PostgreSQL Flexible Server " +
         (if $de.family == "D" then "General Purpose D" else "Memory Optimized E" end) +
         $de.suffix + "v" + $de.version + " Series Compute")}
    end
  elif $bs != null then
    if $tier != "Burstable" then
      {error:"The PostgreSQL SKU family does not match the selected tier."}
    else
      (if $bs.size == "1ms" or $bs.size == "2s" then
        {sku:("B" + ($bs.size | ascii_upcase)), meter:("B" + ($bs.size | ascii_upcase))}
       else
        {sku:("B" + $bs.size), meter:("B" + $bs.size + " vCore")}
       end) as $bs_meter |
      {quantity:730,
       sku:$bs_meter.sku,
       meter:$bs_meter.meter,
       product:"Azure Database for PostgreSQL Flexible Server Burstable BS Series Compute"}
    end
  else
    {error:"Unsupported PostgreSQL SKU: only mapped Burstable BS and D/E vCore families are estimated."}
  end;

def uri_encode:
  @uri | gsub("!"; "%21") | gsub("'"; "%27") | gsub("\\("; "%28") | gsub("\\)"; "%29") | gsub("\\*"; "%2A");

def request($id; $service; $region; $extra):
  ("serviceName eq '" + $service + "' and priceType eq 'Consumption'" +
   (if $region == "" then "" else " and armRegionName eq '" + $region + "'" end) +
   $extra) as $filter |
  {id:$id, url:("https://prices.azure.com/api/retail/prices?api-version=2023-01-01-preview&currencyCode=%27USD%27&%24filter=" +
    ($filter | uri_encode))};

def meter($name; $source; $product; $sku; $meter; $unit; $region; $quantity; $tiered):
  {name:$name, source:$source, product:$product, sku:$sku, meter:$meter,
   unit:$unit, region:$region, quantity:$quantity, tiered:$tiered};

def meter_filter($sku; $meter):
  " and skuName eq '" + $sku + "' and meterName eq '" + $meter + "'";

def blob_retail_sku:
  .STORAGE_ACCESS_TIER + " " + (.STORAGE_SKU_NAME | ltrimstr("Standard_"));

def make_plan:
  $ARGS.named as $args |
  platform_settings as $config |
  ($config | blob_retail_sku) as $blob |
  ($blob + " Data Stored") as $blob_meter |
  $config.ACR_SKU_NAME as $acr |
  ($acr + " Registry Unit") as $acr_meter |
  (($config.APP_NODE_REPLICAS | tonumber) * 730) as $node_hours |
  $args.location as $region |
  # capture() produces no values on mismatch, so provide an explicit fallback.
  (pg_shape($args.sku; $args.tier) // {error:"Unsupported PostgreSQL SKU: only mapped Burstable BS and D/E vCore families are estimated."}) as $pg |
  (if $region == "" then "Select an Azure application region; no prices were looked up."
   elif ($region | test("^[a-z0-9]+$") | not) then
     "Use an Azure region name such as swedencentral; no prices were looked up."
   else null end) as $region_error |
  {region_error:$region_error,
   requests:(if $region_error != null then [] else [
     request("vm"; "Virtual Machines"; $region; " and armSkuName eq '" + $config.APP_NODE_VM_SKU + "'"),
     request("aks"; "Azure Kubernetes Service"; $region; ""),
     request("blob"; "Storage"; $region; meter_filter($blob; $blob_meter)),
     request("logs"; "Log Analytics"; $region; meter_filter("Analytics Logs"; "Analytics Logs Data Ingestion")),
     request("pgstorage"; "Azure Database for PostgreSQL"; $region; meter_filter("Storage"; "Storage Data Stored")),
     (if $pg.error == null then
       request("pgcompute"; "Azure Database for PostgreSQL"; $region; " and productName eq '" + $pg.product + "'")
      else empty end),
     request("acr"; "Container Registry"; "Global"; meter_filter($acr; $acr_meter))
   ] end),
   meters:[
     (meter("App node (" + $region + ")"; "vm"; $config.APP_NODE_RETAIL_PRODUCT; null;
       $config.APP_NODE_RETAIL_METER; "1 Hour"; $region; $node_hours; false) + {arm_sku:$config.APP_NODE_VM_SKU}),
     meter("AKS Automatic hosted control plane"; "aks"; "Azure Kubernetes Service - Automatic"; null;
       "Automatic Hosted Control Plane"; "1 Hour"; $region; 730; false),
     meter("AKS Automatic general-purpose vCPU surcharge"; "aks"; "Azure Kubernetes Service - Automatic"; null;
       "Automatic General Purpose"; "1 Hour"; $region; ($node_hours * ($config.APP_NODE_VCPUS | tonumber)); false),
     meter("Blob " + $blob + " storage"; "blob"; "Blob Storage"; $blob;
       $blob_meter; "1 GB/Month"; $region; 50; true),
     meter("Log Analytics ingestion"; "logs"; "Log Analytics"; "Analytics Logs";
       "Analytics Logs Data Ingestion"; "1 GB"; $region; 5; true),
     meter("PostgreSQL Flexible Server storage"; "pgstorage"; "Azure Database for PostgreSQL Flex Server Storage"; "Storage";
       "Storage Data Stored"; "1 GB/Month"; $region; ($config.POSTGRES_STORAGE_GB | tonumber); true),
     (meter("PostgreSQL compute"; "pgcompute"; $pg.product; ($pg.sku // null);
       ($pg.meter // "vCore"); "1 Hour"; $region; ($pg.quantity // 0); false) +
       {unsupported:$pg.error}),
     meter("ACR " + $acr + " registry"; "acr"; "Container Registry"; $acr;
       $acr_meter; "1/Day"; "Global"; (365 / 12); false)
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
  platform_settings as $config |
  .[0] as $p | .[1:] as $responses |
  (if $p.region_error != null then
    [{name:"pricing", status:"UNKNOWN", detail:$p.region_error}]
   else [$p.meters[] | estimate_item(.; $responses)] end) as $items |
  ($items | map(select(.status == "PASS") | .amount)) as $amounts |
  {currency:"USD", approximate:true, retrieved_at:(now | todateiso8601),
   rounding_policy:"jq double arithmetic; nonnegative amounts rounded to nearest cent (half up) and displayed with two decimals. The subtotal rounds the sum of unrounded supported amounts.",
   assumptions:[
     "Approximate, partial pay-as-you-go USD planning estimate; not billing accuracy. Taxes and discounts excluded.",
     "\($config.APP_NODE_REPLICAS) Linux \($config.APP_NODE_VM_SKU) app node(s) run 730 hours/month; AKS surcharge assumes \($config.APP_NODE_VCPUS) vCPUs per node.",
     "50 GB \($config | blob_retail_sku) Blob data, 5 GB Log Analytics ingestion, \($config.POSTGRES_STORAGE_GB) GB PostgreSQL storage.",
     "Selected supported PostgreSQL Burstable BS or D/E compute runs 730 hours/month; ACR \($config.ACR_SKU_NAME) uses 365/12 days/month.",
     "AKS Automatic hosted system nodes are not billed as customer VMs; PostgreSQL backup allowance and ACR included storage assumed sufficient."
   ],
   items:($items | map(del(.amount))), total_status:"UNKNOWN",
   exclusions:[
     "ACR storage/build usage beyond the selected tier's allowances; Key Vault operations.",
     "Gateway, load balancer, public IP, private DNS queries, disks and network data transfer.",
     "Additional AKS user nodes and system-surge nodes for add-ons or upgrades; actual node counts and sizing are not verified.",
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
