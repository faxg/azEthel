def remediation:
  if .name == "online checks" then
    {owner:"Operator", action:"Fix the local FAIL/UNKNOWN checks above, then rerun ./azethel diagnose.",
     url:"https://github.com/faxg/azEthel#start-here"}
  elif .name == "resource group" then
    {owner:"Operator", action:"Use Select Azure targets in ./azethel menu to choose or create a resource group, or set an existing one with azd env set AZURE_RESOURCE_GROUP <resource-group>; then rerun diagnose.",
     url:"https://learn.microsoft.com/azure/azure-resource-manager/management/manage-resource-groups-cli"}
  elif .name == "deployment preview" then
    {owner:"Operator", action:"Verify resource-group deployment and role-assignment permissions, Bicep settings and Azure errors; rerun diagnose. Azure what-if is read-only but cannot guarantee allocation.",
     url:"https://learn.microsoft.com/azure/azure-resource-manager/templates/deploy-what-if"}
  elif .name == "deployment identity" then
    {owner:"Operator", action:"Sign in with az login and azd auth login using the same account and tenant, or use Sign in to Azure in ./azethel menu. If browser login stalls, use azd auth login --use-device-code if permitted, then rerun diagnose.",
     url:"https://learn.microsoft.com/azure/developer/azure-developer-cli/authenticate-to-azure"}
  elif .name == "azd authentication" then
    {owner:"Operator", action:"Run azd auth login, or use Sign in to Azure in ./azethel menu. If browser login stalls in a dev container, cancel it and use azd auth login --use-device-code if permitted, then rerun ./azethel diagnose.",
     url:"https://learn.microsoft.com/azure/developer/azure-developer-cli/authenticate-to-azure"}
  elif .name == "application workloads" then
    {owner:"Project", action:"Implement Deployments, Services, probes, NetworkPolicies, Gateway and HTTPRoute; replace the placeholder overlay, then verify rollout readiness.",
     url:"https://github.com/faxg/azEthel"}
  elif .name == "application bootstrap" then
    {owner:"Project", action:"Implement idempotent database-role/grant creation, migrations, model catalog and application authentication bootstrap; pass DSNs through Key Vault-backed secrets.",
     url:"https://github.com/faxg/azEthel#initial-ethelapp-administrator"}
  elif .name == "source image builds" then
    {owner:"Project", action:"Implement clean builds of the verified App and Flow commits, push to ACR, and deploy immutable image digests.",
     url:"https://learn.microsoft.com/azure/container-registry/container-registry-tutorial-quick-task"}
  elif .name == "public hostname and TLS" or .name == "managed domain prerequisites" then
    {owner:"Project", action:"Implement Gateway/HTTPRoute and HTTPS certificate wiring; select a customer hostname or opt into the managed-domain preview, then verify public HTTPS.",
     url:"https://learn.microsoft.com/azure/aks/managed-gateway-api"}
  elif .name == "AI model compatibility" then
    {owner:"Operator + Project", action:"Select embedding and reasoning deployments compatible with App/Flow, verify regional quota, and implement endpoint/model configuration and a real model-call smoke test.",
     url:"https://learn.microsoft.com/azure/ai-foundry/how-to/deploy-models-openai"}
  elif .name == "source refs" or (.name | test("Ethel(App|Flow)"; "i")) then
    {owner:"Operator", action:"Run ./azethel diagnose --check-refs; fix source access or select a ref with --app-ref / --flow-ref if verification fails.",
     url:"https://github.com/faxg/azEthel#start-here"}
  elif .name == "Azure readiness" or .name == "Azure prerequisite scope" or .name == "Azure regional prerequisites" or .name == "AKS Automatic and capacity" then
    {owner:"Operator", action:"Sign in with az login and azd auth login; select matching azd subscription/tenant targets, then run ./azethel diagnose --check-azure --check-refs. Review permissions, regional support and all remaining capacity checks before provisioning.",
     url:"https://learn.microsoft.com/azure/aks/quotas-skus-regions"}
  elif (.name | test("PostgreSQL (administrator secret|provisioning)")) then
    {owner:"Operator", action:"Use ./azethel provision to generate/reuse the Key Vault secret and order infrastructure automatically, or --skip-postgres to omit the server. Remove any plaintext password from the azd environment.",
     url:"https://github.com/faxg/azEthel#infrastructure-provisioning"}
  elif (.name | test("PostgreSQL")) then
    {owner:"Operator", action:"Verify the selected PostgreSQL version, SKU/tier, pgvector support and regional quota; adjust --postgres-version / --postgres-sku-name / --postgres-sku-tier and rerun checks.",
     url:"https://learn.microsoft.com/azure/postgresql/flexible-server/concepts-compute"}
  elif (.name | test("region")) then
    {owner:"Operator", action:"Select an allowed EU region with --location / --ai-location and rerun ./azethel diagnose --check-azure.",
     url:"https://github.com/faxg/azEthel#start-here"}
  elif (.name | test("^Microsoft\\.")) or .name == "providers" then
    {owner:"Operator", action:"Run ./azethel provision to register required providers after confirmation, or ask a subscription administrator to register the provider; rerun preflight.",
     url:"https://learn.microsoft.com/azure/azure-resource-manager/management/resource-providers-and-types"}
  elif (.name | test("quota|SKU|AKS regional|managed domain feature|aks-preview")) then
    {owner:"Operator", action:"Inspect the selected region's service availability, SKU restrictions and quota; request missing capacity or choose a supported configuration, then rerun Azure checks.",
     url:"https://learn.microsoft.com/azure/aks/quotas-skus-regions"}
  elif .name == "azd subscription target" then
    {owner:"Operator", action:"Use Select Azure targets in ./azethel menu to discover and confirm subscription, tenant and resource group. Or review the active Azure account and set the intended subscription below; replace the placeholder.",
     commands:["az account show --query '{subscription:id,tenant:tenantId}' -o json",
       "azd env set AZURE_SUBSCRIPTION_ID \"<subscription-id>\""],
     url:"https://learn.microsoft.com/azure/developer/azure-developer-cli/manage-environment-variables"}
  elif .name == "azd tenant target" then
    {owner:"Operator", action:"Use Select Azure targets in ./azethel menu, or set the tenant ID shown by the Azure account below. Replace the placeholder and rerun ./azethel diagnose.",
     commands:["azd env set AZURE_TENANT_ID \"<tenant-id>\""],
     url:"https://learn.microsoft.com/azure/developer/azure-developer-cli/manage-environment-variables"}
  elif (.name | test("Azure context|azd environment")) then
    {owner:"Operator", action:"Run az login and azd auth login, select an azd environment, and align AZURE_SUBSCRIPTION_ID / AZURE_TENANT_ID with the active Azure CLI context before rerunning checks.",
     url:"https://learn.microsoft.com/azure/developer/azure-developer-cli/manage-environment-variables"}
  elif (.name | test("Bicep|project|Kustomize")) then
    {owner:"Operator + Project", action:"Install the required build tool, run az bicep build --file infra/main.bicep and kubectl kustomize k8s/overlays/azure-demo directly, and fix any reported template/manifest errors.",
     url:"https://github.com/faxg/azEthel#start-here"}
  elif (.name | test("AKS Kubernetes|kubectl")) then
    {owner:"Operator", action:"Select a supported AKS version (1.36 or later) and install kubectl within one minor version; rerun diagnose.",
     url:"https://learn.microsoft.com/azure/aks/supported-kubernetes-versions"}
  elif .name == "AI mode" then
    {owner:"Operator", action:"Select --ai-mode managed, existing or disabled, then verify the applications support that configuration.",
     url:"https://github.com/faxg/azEthel#start-here"}
  else
    {owner:"Operator", action:"Install or update the reported prerequisite and rerun ./azethel diagnose; inspect the tool directly if its response could not be verified.",
     url:"https://github.com/faxg/azEthel#start-here"}
  end;
