include "configuration";

def _check($name; $status; $detail): {name: $name, status: $status, detail: $detail};
def _object: if type == "object" then . else {} end;
def _text: if type == "string" then . else "" end;
def _guid: type == "string" and test("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$");
def _aks_version: type == "string" and test("^1\\.[0-9]{2}(\\.[0-9]+)?$");
def _trim: gsub("^\\s+|\\s+$"; "");
def _selection($name; $value; $valid):
  _check($name;
    if $value == "" then "UNKNOWN" elif $valid then "PASS" else "FAIL" end;
    if $value == "" then "Select an explicit value; no fallback is applied."
    elif $valid then "Selection is valid; service support and compatibility are not established."
    else "Invalid selection; inspect the documented configuration choices." end);

def configuration_checks:
  . as $v |
  _selection("AKS Kubernetes version"; $v.aks;
    ($v.aks | _aks_version) and (($v.aks | split(".")[1] | tonumber?) // 0) >= 36),
  _selection("PostgreSQL version"; $v.pg_version; ($v.pg_version | test("^[0-9]{2}$"))),
  _selection("PostgreSQL SKU selection"; $v.pg_sku; ($v.pg_sku | test("^[A-Za-z0-9_]+$"))),
  _selection("PostgreSQL SKU tier"; $v.pg_tier; (["Burstable", "GeneralPurpose", "MemoryOptimized"] | index($v.pg_tier)) != null),
  _selection("AI mode"; $v.ai_mode; (["managed", "existing", "disabled"] | index($v.ai_mode)) != null),
  (if ($v.phase | _trim | ascii_downcase) == "false" then
    _check("PostgreSQL administrator secret"; "PASS"; "PostgreSQL is skipped; use ./azethel provision to enable it.")
  elif (["", "true"] | index($v.phase | _trim | ascii_downcase)) == null then
    _check("PostgreSQL provisioning"; "FAIL"; "PROVISION_POSTGRES must be true or false; use ./azethel provision or --skip-postgres.")
  elif ($v.secret | _trim | test("^akvs://[0-9a-fA-F-]{36}/[a-zA-Z0-9-]{3,24}/[a-zA-Z0-9-]+$")) then
    _check("PostgreSQL administrator secret"; "PASS"; "An azd Key Vault secret reference is present; its value and deployment permission are not inspected.")
  elif ($v.secret | _trim) == "" then
    _check("PostgreSQL administrator secret"; "PASS"; "./azethel provision generates and stores the credential in Key Vault before creating PostgreSQL; no manual phase selection is needed.")
  else
    _check("PostgreSQL administrator secret"; "FAIL"; "POSTGRES_ADMIN_PASSWORD must be an azd Key Vault reference, not a local plaintext value.")
  end),
  _check("AI model compatibility"; "UNKNOWN";
    if $v.ai_mode == "disabled" then "The selected applications have not been proven to avoid model calls."
    elif $v.ai_mode == "existing" then "Existing endpoints, embedding and reasoning deployments, and model compatibility are not verified."
    else "Embedding and reasoning models, deployment SKUs, regional availability and quota are not verified." end);

def azure_cli_version_check:
  (_object | .["azure-cli"] | _text) as $v |
  if ($v | test("^[0-9]+\\.[0-9]+\\.[0-9]+$")) then
    ($v | split(".") | map(tonumber)) as $parts |
    _check("Azure CLI version";
      if $parts[0] > 2 or ($parts[0] == 2 and $parts[1] >= 86) then "PASS" else "FAIL" end;
      "Azure CLI 2.86.0 or later is required.")
  else _check("Azure CLI version"; "UNKNOWN"; "Azure CLI did not return a recognizable version.") end;

def kubectl_version_check($target):
  (_object | .clientVersion | _object) as $v |
  if ($target | _aks_version) and ($v.major | type == "string" and test("^[0-9]+$"))
      and ($v.minor | type == "string" and test("^[0-9]+\\+?$")) then
    ($target | split(".")[1] | tonumber) as $target_minor |
    ($v.minor | rtrimstr("+") | tonumber) as $minor |
    _check("kubectl version";
      if $v.major == "1" and $minor >= $target_minor - 1 and $minor <= $target_minor + 1 then "PASS" else "FAIL" end;
      "kubectl must be within one minor version of the selected Kubernetes version.")
  else _check("kubectl version"; "UNKNOWN"; "Client version or target version is unavailable; compatibility is not verified.") end;

def _target_check($name; $variable; $active; $target):
  if $target == "" then
    _check($name; "UNKNOWN"; "The selected azd environment has no \($variable); select its target explicitly.")
  elif ($target | _guid | not) then
    _check($name; "FAIL"; "\($variable) is not a valid GUID; IDs are omitted.")
  elif ($active | _guid | not) then
    _check($name; "UNKNOWN"; "The active Azure CLI context has no valid ID to compare; IDs are omitted.")
  elif ($active | ascii_downcase) != ($target | ascii_downcase) then
    _check($name; "FAIL"; "The selected azd target and active Azure CLI context differ; align them explicitly. IDs are omitted.")
  else _check($name; "PASS"; "The selected azd target matches the active Azure CLI context; IDs are omitted.") end;

def azure_context($subscription_target; $tenant_target):
  _object as $v |
  (($v.id | _guid) and $v.state == "Enabled") as $enabled |
  [
    (if ($v.id | _guid | not) then
      _check("Azure context"; "UNKNOWN"; "Azure CLI did not return a valid active subscription.")
    elif ($v.state | type) != "string" or $v.state == "" then
      _check("Azure context"; "UNKNOWN"; "The active subscription state is unavailable.")
    elif $v.state != "Enabled" then
      _check("Azure context"; "FAIL"; "The active Azure subscription is not enabled.")
    else _check("Azure context"; "PASS"; "An enabled Azure subscription is selected; permissions are not verified.") end),
    _target_check("azd subscription target"; "AZURE_SUBSCRIPTION_ID"; (if $enabled then $v.id else "" end); $subscription_target),
    _target_check("azd tenant target"; "AZURE_TENANT_ID"; (if $enabled then $v.tenantId else "" end); $tenant_target)
  ] as $checks |
  {checks: $checks, subscription: (if all($checks[]; .status == "PASS") then $v.id else "" end)};

def provider_states:
  . as $response |
  ["Microsoft.Authorization", "Microsoft.Compute", "Microsoft.ContainerRegistry",
   "Microsoft.ContainerService", "Microsoft.CognitiveServices", "Microsoft.DBforPostgreSQL",
   "Microsoft.Insights", "Microsoft.KeyVault", "Microsoft.ManagedIdentity", "Microsoft.Network",
   "Microsoft.OperationalInsights", "Microsoft.PolicyInsights", "Microsoft.Storage"] |
  map(. as $name |
    (if ($response | type) == "array" then
      [$response[] | _object | select((.namespace | _text | ascii_downcase) == ($name | ascii_downcase))]
    else [] end) as $matches |
    {namespace:$name, registrationState:(
      if ($matches | length) == 1 and ($matches[0].registrationState | _text) != ""
      then $matches[0].registrationState else "Unknown" end)});

def provider_checks:
  provider_states[] |
  _check(.namespace;
    if .registrationState == "Registered" then "PASS"
    elif .registrationState == "NotRegistered" then "FAIL"
    elif .registrationState == "Registering" then "FAIL"
    elif .registrationState == "Unregistering" then "FAIL"
    else "UNKNOWN" end;
    if .registrationState == "Registered" then "Registered; no provider registration was changed."
    elif .registrationState == "Unknown" then "Provider registration state is unavailable or ambiguous."
    else "Registration state is \(.registrationState); provisioning must wait for registration to complete." end);

def aks_version_check($configured):
  _object as $response |
  (if ($response.orchestrators | type) == "array" then
    [$response.orchestrators[] | _object |
      {version: (if .orchestratorType == "Kubernetes" then .orchestratorVersion else null end), preview: .isPreview, patches: null}]
  elif ($response.values | type) == "array" then
    [$response.values[] | _object |
      {version, patches: .patchVersions, preview: (
        if .isPreview == null and .isDefault == true and
          ((.capabilities | _object | .supportPlan | arrays) // [] | index("KubernetesOfficial")) != null
        then false else .isPreview end)}]
  else [] end) as $rows |
  [$rows[] | select(.version | _aks_version)] as $valid |
  [$valid[] | . as $row |
    select(.version == $configured or (.version | startswith($configured + "."))
      or ($configured | startswith($row.version + "."))) |
    . + {patch_status: (
      if .version == $configured or (.version | startswith($configured + ".")) then "listed"
      elif (.patches | type) != "object" then "unknown"
      elif (.patches | has($configured) | not) then "absent"
      elif (.patches[$configured] | type) != "object" then "unknown"
      else "listed" end)}] as $selected |
  if ($configured | _aks_version | not) then
    _check("AKS regional version"; "FAIL"; "Select a valid AKS Kubernetes version before querying regional support.")
  elif ($configured | split(".")[1] | tonumber) < 36 then
    _check("AKS regional version"; "FAIL"; "The managed application-routing Gateway baseline requires AKS 1.36 or later.")
  elif any($selected[]; .preview == false and .patch_status == "listed") then
    _check("AKS regional version"; "PASS"; "The selected version is listed as GA; Automatic support and allocation remain unverified.")
  elif ($valid | length) == 0 or any($selected[]; (.preview | type) != "boolean" or .patch_status == "unknown")
      or any($rows[]; (.version | _aks_version | not) or (.preview | type) != "boolean") then
    _check("AKS regional version"; "UNKNOWN"; "Version or explicit preview metadata is unavailable; GA support is not verified.")
  else _check("AKS regional version"; "FAIL"; "The selected version is not listed as a supported GA version.") end;

def _app_sku_rows:
  if type == "array" then
    [.[] | _object | select((.name | _text | ascii_downcase) == (platform_settings.APP_NODE_VM_SKU | ascii_downcase) and .resourceType == "virtualMachines")]
  else [] end;

def app_vm_family:
  _app_sku_rows |
  if length == 1 and (.[0].family | type == "string" and test("^[A-Za-z0-9_]+$"))
  then .[0].family else "" end;

def app_node_sku_check:
  . as $response | _app_sku_rows as $matches |
  if ($response | type) != "array" or ($matches | length) > 1 then
    _check("app node SKU"; "UNKNOWN"; "Node SKU availability is unavailable or ambiguous.")
  elif ($matches | length) == 0 then
    if all($response[]; type == "object" and (.name | _text) != "" and (.resourceType | _text) != "") then
      _check("app node SKU"; "FAIL"; "\(platform_settings.APP_NODE_VM_SKU) was not listed in the selected region.")
    else _check("app node SKU"; "UNKNOWN"; "Node SKU response contains incomplete metadata.") end
  elif ($matches[0].restrictions | type) != "array" then
    _check("app node SKU"; "UNKNOWN"; "SKU restrictions were not returned.")
  elif ($matches[0].restrictions | length) == 0 then
    _check("app node SKU"; "PASS"; "Listed without subscription restrictions; allocation is not guaranteed.")
  elif any($matches[0].restrictions[]; (_object | .type) == "Location") then
    _check("app node SKU"; "FAIL"; "\(platform_settings.APP_NODE_VM_SKU) has a location restriction in the selected region.")
  else _check("app node SKU"; "UNKNOWN"; "SKU restrictions require explicit zone and capacity review.") end;

def _quota_count:
  if type == "string" and test("^[0-9]+$") then tonumber else . end;

def compute_quota_checks($family):
  . as $response |
  [{name: "regional vCPU quota", key: "cores"}, {name: "app VM family vCPU quota", key: $family}][] as $quota |
  (if ($response | type) == "array" and $quota.key != "" then
    [$response[] | _object | select((.name | _object | .value | _text | ascii_downcase) == ($quota.key | ascii_downcase)) |
      (.limit, .currentValue) |= _quota_count]
  else [] end) as $matches |
  if ($matches | length) == 1 and
    all($matches[0] | .limit, .currentValue; type == "number" and isfinite and . >= 0 and floor == .) then
    ($matches[0].limit - $matches[0].currentValue) as $remaining |
    (platform_settings | (.APP_NODE_VCPUS | tonumber) * (.APP_NODE_REPLICAS | tonumber)) as $required |
    _check($quota.name; if $remaining >= $required then "PASS" else "FAIL" end;
      "\($remaining) vCPUs available; \(platform_settings.APP_NODE_REPLICAS) app node(s) need \($required). System, gateway and surge headroom remain unverified.")
  else _check($quota.name; "UNKNOWN"; "Quota usage or the SKU family is unavailable, incomplete or ambiguous.") end;

def postgres_sku_check($sku; $tier):
  (if type == "object" then .value else . end) as $response |
  if ($response | type) != "array" or $sku == "" or $tier == "" then
    _check("PostgreSQL regional SKU"; "UNKNOWN"; "Regional SKU metadata or the selected SKU and tier is unavailable.")
  else
    [$response[] | _object |
      if has("supportedServerEditions") then
        if (.supportedServerEditions | type) == "array" then
          .supportedServerEditions[] | _object as $edition |
          if ($edition.supportedServerSkus | type) == "array" then
            $edition.supportedServerSkus[] | _object | {name: .name, tier: $edition.name}
          else {} end
        else {} end
      else . end] as $rows |
    [$rows[] | _object | select((.name | _text | ascii_downcase) == ($sku | ascii_downcase))] as $matches |
    if any($matches[]; (.tier | _text | ascii_downcase) == ($tier | ascii_downcase)) then
      _check("PostgreSQL regional SKU"; "PASS"; "The selected SKU and tier are listed; version support, quota and allocation are not verified.")
    elif any($matches[]; (.tier | _text) == "") or
        any($rows[]; type != "object" or (.name | _text) == "" or (.tier | _text) == "") then
      _check("PostgreSQL regional SKU"; "UNKNOWN"; "SKU or tier metadata is incomplete or uses an unsupported response shape.")
    else _check("PostgreSQL regional SKU"; "FAIL"; "The selected SKU and tier combination is not listed in the selected region.") end
  end;

def managed_domain_check:
  (_object | .properties | _object | .state | _text) as $state |
  _check("managed domain feature";
    if $state == "" then "UNKNOWN" elif $state == "Registered" then "PASS" else "FAIL" end;
    if $state == "" then "Feature registration state is unavailable; no registration was changed."
    elif $state == "Registered" then "The managed-domain preview feature is registered; no changes were made."
    else "The managed-domain preview feature is not registered; no changes were made." end);

def aks_preview_check:
  if type != "array" then
    _check("aks-preview extension"; "UNKNOWN"; "Installed extension metadata is unavailable.")
  elif any(.[]; (_object | .name) == "aks-preview") then
    _check("aks-preview extension"; "PASS"; "Installed; no extension changes were made.")
  elif any(.[]; type != "object" or (.name | _text) == "") then
    _check("aks-preview extension"; "UNKNOWN"; "Installed extension metadata is incomplete.")
  else _check("aks-preview extension"; "FAIL"; "aks-preview is not installed; no extension was installed.") end;
