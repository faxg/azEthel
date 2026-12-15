#!/usr/bin/env bats
load test_helper

setup() {
  setup_cli
  export AZD_VALUES
  AZD_VALUES=$'AZURE_ENV_NAME="fixture"\nAZURE_TENANT_ID="22222222-2222-2222-2222-222222222222"\nAI_ACCOUNT_ENDPOINT="https://ai-fixture.openai.azure.com/"\nAI_EMBEDDING_DEPLOYMENT_NAME="ethel-embedding"\nAI_INFERENCE_DEPLOYMENT_NAME="ethel-reasoning"\nRUNTIME_IDENTITY_CLIENT_ID="33333333-3333-3333-3333-333333333333"\nKEY_VAULT_NAME="kv-fixture"'
}

@test "renderer scopes nonsecret runtime resources to the selected azd environment" {
  run "$TEST_ROOT/scripts/render-foundry-runtime.sh" fixture
  [ "$status" -eq 0 ]
  [[ "$output" == *'name: ethelflow-model-catalog'* ]]
  [[ "$output" == *'endpoint: https://ai-fixture.openai.azure.com/'* ]]
  [[ "$output" == *'name: ethel-runtime'* ]]
  [[ "$output" == *'keyvaultName: "kv-fixture"'* ]]
  [[ "$output" == *'name: ethelflow-ai-provider'* ]]
  [[ "$output" != *'${'* && "$output" != *'fixture-model-api-key'* ]]
  grep -q '^azd --cwd .* env get-values --environment fixture --no-prompt$' "$TOOL_LOG"
}

@test "renderer refuses incomplete or invalid Foundry outputs" {
  AZD_VALUES=$'AZURE_ENV_NAME="fixture"\nAZURE_TENANT_ID="invalid"'
  export AZD_VALUES
  run "$TEST_ROOT/scripts/render-foundry-runtime.sh" fixture
  [ "$status" -eq 1 ]
  [[ "$output" == *'missing AI_ACCOUNT_ENDPOINT'* ]]
  [[ "$output" != *'apiVersion: v1'* ]]

  AZD_VALUES=$'AZURE_ENV_NAME="fixture"\nAZURE_TENANT_ID="22222222-2222-2222-2222-222222222222"\nAI_ACCOUNT_ENDPOINT="https://attacker.example/"\nAI_EMBEDDING_DEPLOYMENT_NAME="ethel-embedding"\nAI_INFERENCE_DEPLOYMENT_NAME="ethel-reasoning"\nRUNTIME_IDENTITY_CLIENT_ID="33333333-3333-3333-3333-333333333333"\nKEY_VAULT_NAME="kv-fixture"'
  export AZD_VALUES
  run "$TEST_ROOT/scripts/render-foundry-runtime.sh" fixture
  [ "$status" -eq 1 ]
  [[ "$output" == *'AI_ACCOUNT_ENDPOINT is not a valid Azure OpenAI account endpoint'* ]]
  [[ "$output" != *'apiVersion: v1'* ]]
}
