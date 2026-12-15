import "settings" as $configuration {search: "../../config"};

def platform_settings:
  $configuration[0].data |
  if type == "object" and length > 0 and
    all(to_entries[]; (.key | test("^[A-Z][A-Z0-9_]+$")) and
      (.value | type == "string" and length > 0 and (test("[\u0000\r\n]") | not))) and
    all(.DEFAULT_AZURE_LOCATION, .DEFAULT_AZURE_AI_LOCATION, .DEFAULT_AKS_KUBERNETES_VERSION,
      .DEFAULT_POSTGRES_VERSION, .DEFAULT_POSTGRES_SKU_NAME, .DEFAULT_POSTGRES_SKU_TIER,
      .DEFAULT_AZURE_AI_MODE, .DEFAULT_AZURE_AI_ACTIVE_KEY, .DEFAULT_PROJECT_PREFIX;
      type == "string" and length > 0) and
    (.DEFAULT_AZURE_AI_ACTIVE_KEY as $active | ["key1", "key2"] | index($active) != null) and
    all(.APP_NODE_VCPUS, .APP_NODE_REPLICAS, .APP_NODE_MAX_NODES, .POSTGRES_STORAGE_GB;
      type == "string" and test("^[1-9][0-9]*$")) and
    all(.DEFAULT_AZURE_AI_EMBEDDING_CAPACITY, .DEFAULT_AZURE_AI_INFERENCE_CAPACITY;
      type == "string" and test("^[1-9][0-9]*$")) and
    all(.DEFAULT_AZURE_AI_EMBEDDING_DEPLOYMENT_NAME, .DEFAULT_AZURE_AI_EMBEDDING_MODEL_NAME,
      .DEFAULT_AZURE_AI_EMBEDDING_MODEL_VERSION, .DEFAULT_AZURE_AI_EMBEDDING_SKU_NAME,
      .DEFAULT_AZURE_AI_INFERENCE_DEPLOYMENT_NAME, .DEFAULT_AZURE_AI_INFERENCE_MODEL_NAME,
      .DEFAULT_AZURE_AI_INFERENCE_MODEL_VERSION, .DEFAULT_AZURE_AI_INFERENCE_SKU_NAME;
      type == "string" and length > 0 and (test("[\u0000\r\n]") | not)) and
    (.DEFAULT_AZURE_AI_EMBEDDING_DEPLOYMENT_NAME | test("^[A-Za-z0-9][A-Za-z0-9-]{0,63}$")) and
    (.DEFAULT_AZURE_AI_INFERENCE_DEPLOYMENT_NAME | test("^[A-Za-z0-9][A-Za-z0-9-]{0,63}$")) and
    (.APP_NODE_VM_SKU | type == "string" and test("^[A-Za-z0-9_]+$")) and
    .AKS_SKU_NAME == "Automatic" and .AKS_SKU_TIER == "Standard" and
    (.ACR_SKU_NAME as $sku | ["Basic", "Standard", "Premium"] | index($sku) != null) and
    (.KEY_VAULT_SKU_NAME as $sku | ["standard", "premium"] | index($sku) != null) and
    (.KEY_VAULT_ENABLE_PURGE_PROTECTION as $enabled | ["true", "false"] | index($enabled) != null) and
    (.STORAGE_SKU_NAME | type == "string" and test("^Standard_(LRS|ZRS|GRS|RAGRS|GZRS|RAGZRS)$")) and
    (.STORAGE_ACCESS_TIER as $tier | ["Hot", "Cool", "Cold"] | index($tier) != null) and
    .LOG_ANALYTICS_SKU_NAME == "PerGB2018" and
    all(.APP_NODE_RETAIL_PRODUCT, .APP_NODE_RETAIL_METER; type == "string" and length > 0) and
    ((.APP_NODE_MAX_NODES | tonumber) >= (.APP_NODE_REPLICAS | tonumber))
  then . else error("Invalid platform settings in config/settings.json.") end;
