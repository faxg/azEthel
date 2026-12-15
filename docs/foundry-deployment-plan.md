# Foundry model endpoints for azEthel

**Status:** Proposed implementation plan, researched 2026-12-15. No Azure
resources, model deployments, Kubernetes objects or credentials were changed.
This supplements [the deployment architecture](../.azure/deployment-plan.md#7-foundry-deployment-modes).
Implementation and billable deployment require a subsequent approval.

## 1. Outcome and scope

Add a Microsoft Foundry resource to the **selected azd environment's existing
resource group**, deploy compatible embedding and inference models, and deliver
working private model access to AKS workloads. Do not create a separate Foundry
resource group, replace AKS, or deploy Foundry-hosted agents.

Use the existing Bicep/azd lifecycle and Kustomize. Application/data and AI
locations each default to `swedencentral` in
[shared settings](../config/settings.json); either can be selected differently.
Honor saved choices; do not hardcode a region or the current group.

All cluster workloads should have network reachability to the model endpoint.
Inject the provider credential **into the environment of the EthelFlow pods
that require it**; use Kubernetes Secret references rather than literal keys.
Other workloads can opt into the same contract. EthelApp calls EthelFlow rather
than the model directly, and system pods do not need the model key.

Full application installation, database bootstrap, ingress/TLS and workload
sizing remain separate work. An AI smoke-test Job must be independently runnable
before those workloads exist, using the exact Flow image's provider adapters
and synthetic inputs without requiring its database-backed services. Full
App/Flow acceptance follows their deployment.

## 2. Evidence and gaps

Source analysis used the exact commits in [sources.json](../config/sources.json):

- EthelApp `f9dd2ba7ba34bd91d0bdb48816a70a4c5b770aed`.
- EthelFlow `ba14c73b38d3a4a7ced312b2894631cf7e8fd555`.

| Area | Verified state | Required addition |
|---|---|---|
| Resource graph | [Main Bicep](../infra/main.bicep) creates network, shared services, identities, AKS and optional PostgreSQL; no AI resource | Foundry account and project, model deployments, private endpoint and safe outputs |
| AKS identity | OIDC, Workload Identity and Key Vault CSI rotation are enabled in [AKS Bicep](../infra/modules/aks.bicep) | Kubernetes ServiceAccount, pod labels and SecretProviderClass |
| Federation | Existing runtime identity trusts `system:serviceaccount:ethel:ethel-runtime` | Materialize that exact ServiceAccount with the runtime client ID |
| Secret access | Runtime identity already has Key Vault Secrets User; bootstrap identity has Secrets Officer | Store the AI key securely and expose only the required secret references |
| Networking | [VNet](../infra/modules/network.bicep) has AKS and delegated PostgreSQL subnets, but no AI endpoint or DNS | Reuse an eligible existing subnet if supported; add endpoint and VNet-linked private DNS |
| Workloads | [Kustomize base](../k8s/base/kustomization.yaml) contains namespace/settings/node pool only | Reusable AI config, secret delivery and a model smoke Job; later App/Flow wiring |
| Runtime auth | Pinned Flow reads provider API-key environment variables and sends `api-key` headers | Key delivery is required; Workload Identity is not a drop-in model-auth replacement |

### Read-only Azure snapshot

The saved default environment was `ethel-smoke`, targeting resource group
`rg-ethel-56e69e0f`. Inventory showed AKS and Key Vault in Sweden Central and no
`Microsoft.CognitiveServices/accounts` resource in that group. AKS reported
`Updating`, with OIDC, Workload Identity and Key Vault CSI enabled, Azure CNI
Overlay/Cilium and load-balancer outbound connectivity. This is not a health
check; wait for stable successful provisioning before applying changes.

On 2026-12-15, read-only Sweden Central subscription model/usage listings
returned the following. They are a point-in-time snapshot, not deployed models:

| Model/version | Regional SKU | Allocated / limit | Lifecycle reported |
|---|---|---|---|
| `text-embedding-3-large` / `1` | `Standard` | 0 / 350 quota units | GenerallyAvailable; SKU deprecation date 2028-02-09 |
| `gpt-5.4-mini` / `2026-03-17` | `DataZoneStandard` | 0 / 200 quota units | GenerallyAvailable; SKU deprecation date 2027-09-21 |
| `gpt-5.1` / `2025-11-13` | `Standard` | 0 / 300 quota units | GenerallyAvailable; SKU deprecation date 2027-07-13 |
| `gpt-4.1-mini` / `2025-04-14` | `Standard` | 0 / 200 quota units | Legacy; SKU deprecation date 2027-04-14 |

Quota must be matched using each SKU's exact returned `usageName`; naming
patterns differ between models. Refresh versions, lifecycle, SKU and quota
immediately before deployment; positive quota does not guarantee allocation or
API/file compatibility. No keys were read. Sweden Central gives access to newer
choices than the earlier Switzerland North snapshot.

## 3. Application/model contract

The source's [example model catalog](https://gitlab.com/ethz-ai-for-education/ethel/ethelflow/-/blob/ba14c73b38d3a4a7ced312b2894631cf7e8fd555/infra/model-catalog.example.yaml)
requires **two deployments**, not an arbitrary set of LLMs:

| Purpose | Proposed initial deployment | Required configuration |
|---|---|---|
| Embeddings | Alias `ethel-embedding`, model `text-embedding-3-large`, version `1` | Tenant `ethz`; space/table `ada3_large`; 3072 dimensions; tokenizer `cl100k_base`; catalog input-token bound 8192 |
| Inference class `reasoning` | Alias `ethel-reasoning`, candidate `gpt-5.4-mini`, version `2026-03-17`, `DataZoneStandard` | Chat Completions for normal calls; Responses for provider-file inputs; structured JSON-schema output |

These are proposed initial selections, not confirmed compatibility or claims
about ETHEL's private production catalog. Microsoft documents GPT-5.4 mini as
supporting Chat Completions, Responses and structured outputs, but the
**pinned Flow version and its exact preview API/file paths have not been tested
with it**. Make real compatibility checks a release gate; if a newer API
version is needed, first determine whether the existing SDK and configurable
API-version fields support it. If not, report the blocker instead of assuming
an upstream code change. `gpt-5.1` is an alternative if regional Standard
processing is preferred, but needs the same tests. Do not silently substitute a
model or global SKU.

Important source details:

- The inference class name `reasoning` does **not** mandate an o-series model.
  The catalog selects the actual model deployment.
- Start the candidate at `reasoning_effort: low` and `max_output_tokens: 8192`;
  validate actual response quality and any App/workspace effort overrides.
  Reasoning tokens count toward the output limit. Flow sends
  `max_completion_tokens` for Chat Completions and `max_output_tokens` for
  Responses. For a non-reasoning fallback, use an appropriate output limit and
  `reasoning_effort: null`: Flow then omits effort and rejects effort overrides.
- Flow's embedding agent does not send a `dimensions` override. The deployment
  must return 3072 dimensions; selecting a smaller embedding model is not a
  transparent cost optimization. Changing spaces/models requires an explicit
  vector-data migration and re-embedding strategy.
- The pinned [database migration](https://gitlab.com/ethz-ai-for-education/ethel/ethelflow/-/blob/ba14c73b38d3a4a7ced312b2894631cf7e8fd555/alembic/versions/d0ba8ffdd976_create_embedding_tables_from_model_catalog.py)
  creates `vector(3072)` and an HNSW `halfvec(3072)` expression index. PostgreSQL
  must allow/install a compatible `vector` extension before full RAG acceptance.
- There is no required separate low-latency, image-generation, OCR, Azure AI
  Search or hosted-agent deployment in the 13-process baseline. File extraction
  is an existing Flow process; retrieval uses PostgreSQL vectors.

### Required endpoint paths

Use the account's HTTPS OpenAI root
`https://<account>.openai.azure.com/` in the catalog, not a Foundry project URL.

| Operation | Exact pinned-client contract to test |
|---|---|
| Embedding | `/openai/deployments/<embedding-alias>/embeddings?api-version=2025-04-01-preview` |
| Normal inference, streaming and structured output | `/openai/deployments/<reasoning-alias>/chat/completions?api-version=2025-04-01-preview` |
| File-backed inference | `/openai/v1/responses`, with the deployment alias as `model` |
| Provider-file upload/delete | `/openai/files` and `/openai/files/<id>` using `2025-04-01-preview`; upload purpose `assistants` |

Initially set `ETHELFLOW_AZURE_OPENAI_API_VERSION=2025-04-01-preview` for
embedding/chat clients, **and** the corresponding interface versions in the
catalog; the SDK clients do not derive that environment setting from the catalog.
The exact preview-version/model combination is unverified. If a newer supported
API is required, test changing these existing settings and interfaces against
the pinned image before treating an upstream change as necessary.

Start the installation catalog from the public example, replace endpoints and
aliases, and name the single provider `azethel`. Keep the `ethz` tenant and the
source [derivation registry](https://gitlab.com/ethz-ai-for-education/ethel/ethelflow/-/blob/ba14c73b38d3a4a7ced312b2894631cf7e8fd555/k8s/derivation_registry.yaml)
profiles aligned. Explicitly validate PDF/image file input, structured outputs,
upload purposes and deletion. Advertise only tested capabilities; disabling a
required attachment path is a documented reduced-function mode, not full success.

## 4. Infrastructure and network design

Add an `infra/modules/foundry.bicep` module alongside the existing modules:

1. Create `Microsoft.CognitiveServices/accounts`, kind `AIServices`, SKU `S0`,
   with a stable unique account/custom-subdomain name and existing azEthel tags.
   Add a lightweight child Foundry project for portal organization, playground
   testing and future evaluation/monitoring. Give the developer appropriate
   project permissions and output its nonsecret ID/endpoint. EthelFlow still
   calls the account's OpenAI endpoint and uses account deployments. A project
   alone does not collect EthelFlow traces: model metrics/diagnostics and any
   Application Insights instrumentation or cost must be configured and verified
   separately. Do not add a hosted-agent capability host or agent subnet.
2. Deploy the two model children with explicit model/version, deployment alias,
   SKU and capacity. Serialize deployment writes if the service requires it.
   Initially use Sweden Central `Standard` for embeddings and
   `DataZoneStandard` for the GPT-5.4 mini candidate, subject to compatibility
   and residency review.
   Begin capacity planning at 10 quota units per deployment, subject to the live
   model's valid capacity range/step and throughput tests; do not equate quota
   units across models or promise a concurrency level.
3. Keep key-based local auth enabled for the pinned Flow adapters. Set public
   network access disabled from initial creation; no temporary public exception.
4. Keep the existing single VNet. Prefer the nondelegated `aks-user` subnet for
   the private endpoint after checking AKS Automatic/Azure policy support, free
   IPs including node scale/upgrade headroom, and required subnet network
   policies. The API-server and PostgreSQL subnets are delegated for specific
   services and cannot simply host arbitrary resources. Use a separate small
   nondelegated subnet only if validation shows node-subnet sharing is
   unsupported, unsafe for capacity, or policy requires it; do not add one by
   default. This is a subnet within the same VNet, not another VNet.
5. Create the private endpoint in the VNet's region, targeting the Foundry
   account's `account` subresource. Link DNS zones to the AKS VNet and attach a
   private DNS zone group: `privatelink.openai.azure.com`,
   `privatelink.cognitiveservices.azure.com`, and
   `privatelink.services.ai.azure.com`. Use the endpoint's returned DNS
   configurations; do not hand-build private IP records.
6. All pods, including later application nodes, resolve the normal account
   hostname to private IPs through CoreDNS/Azure DNS and connect on TCP 443.
   Preserve existing egress. Where restrictive policies exist, permit DNS
   UDP/TCP 53 to the cluster resolver and HTTPS to the endpoint IPs/subnet;
   include Key Vault and identity-service connectivity needed for CSI token
   exchange. Inventory existing NSGs, routes and NetworkPolicies before changes.

Resource -> endpoint -> DNS links/zone group -> in-cluster tests must complete
in dependency order. A private endpoint secures connectivity, not authentication.
Keep HTTPS hostnames for TLS/SNI; never replace the catalog endpoint with an IP.
Foundry's resource location need not equal its resource group's location.

The project makes the portal and playground useful, but it does not bypass
network isolation. With public access disabled, data-plane testing requires a
supported private connection and DNS from the developer's browser/client;
verify the chosen playground scenario actually works. Use the AKS smoke Job
when the developer machine is outside the VNet. Control-plane visibility and
project creation alone do not prove playground or model API reachability.

Regional Standard processing follows the selected Azure **geography**, not a
single-region guarantee; Data Zone processing follows its data-zone boundary.
Private Link does not change processing residency. The proposed inference SKU
uses the EU Data Zone, not strictly Sweden-only processing. Verify policy and
terms before approving it; reject global processing by default.

## 5. Credential and Kubernetes configuration delivery

### Initial implementation: Key Vault -> CSI -> environment reference

The pinned [catalog loader](https://gitlab.com/ethz-ai-for-education/ethel/ethelflow/-/blob/ba14c73b38d3a4a7ced312b2894631cf7e8fd555/ethelflow/model_catalog.py)
derives the key variable from the **provider name**. With provider `azethel`,
the required name is `ETHELFLOW_PROVIDER_AZETHEL_API_KEY`; setting only
`AZURE_OPENAI_API_KEY` will not work.

1. Write the account's active key directly to an `ai-provider-api-key` secret in
   the existing Key Vault through a secure Bicep secret resource using
   `listKeys()`. Never output it, save it in azd `.env`, pass it on command
   lines, bake it into images, or commit literal/base64 keys into YAML.
   Confirm the chosen vault deployment API and deploying identity support this
   ARM secret write before relying on it; preserve the existing explicit
   Key Vault access-repair behavior. Reuse an existing canonical secret on
   ordinary retries; write on creation or explicit repair/rotation, not on every
   infrastructure deployment.
2. Create `ethel-runtime` ServiceAccount in namespace `ethel`, annotate
   `azure.workload.identity/client-id` with `RUNTIME_IDENTITY_CLIENT_ID`, and
   label consuming pod templates `azure.workload.identity/use: "true"`.
   Reuse the exact existing federated subject and tenant.
3. Add a namespace-scoped Azure `SecretProviderClass` using that runtime client
   ID, tenant and vault. Mount `ai-provider-api-key` read-only and use
   `secretObjects` to synchronize only that value into an Opaque Secret named
   `ethel-ai-provider`, key `api-key`.
4. Each authorized consumer mounts the CSI volume and uses explicit
   `env[].valueFrom.secretKeyRef` to map `api-key` to
   `ETHELFLOW_PROVIDER_AZETHEL_API_KEY`. The manifest contains references, not
   credentials. CSI synchronization requires a mounting pod; handle startup
   ordering and do not assume the Secret exists before the first mount.
5. Mount nonsecret catalog/registry ConfigMaps read-only at
   `/etc/ethelflow/catalog.yaml` and
   `/etc/ethelflow/derivation_registry.yaml`; configure
   `ETHELFLOW_MODEL_CATALOG_PATH` and `ETHELFLOW_DERIVATION_REGISTRY_PATH`.
   Set `ETHELFLOW_RUNTIME_MODE=deployed` on all 13 Flow processes.
6. Inject the provider key into Flow main, embedding, reasoning and
   provider-files. **Main requires every catalog provider key at startup** even
   though it delegates model work. Other baseline workers need their own
   documented config, not automatically the model key. Mount the same catalog
   for vector consumers and version-matched migrations as required.
7. EthelApp gets `CHATAPI_BASE_URL` pointing to the private Flow main Service
   and `CHATAPI_API_KEY` referencing the separate application-to-Flow
   credential. Do not confuse this key, Flow's access-token signing secret, or
   the AI account key. Never send provider keys to browser-side configuration.

An env file is unnecessary: the pinned code reads process environment variables,
not an arbitrary mounted provider-key file. CSI plus `secretKeyRef` avoids an
entrypoint wrapper. Restrict Kubernetes Secret read/pod-create/exec privileges;
Secret encoding is not access control. The existing runtime identity has
vault-wide read access, so this is not per-process isolation at the vault layer.

For another namespace, explicitly create its ServiceAccount, federated subject
and SecretProviderClass; Kubernetes Secrets cannot be referenced cross-namespace.
New workloads using this contract can access the same endpoint without changing
the AKS/node identities or granting model access to the kubelet.

### Rotation and future keyless auth

CSI autorotation updates mounted files/synchronized Secrets, **not environment
variables or cached clients**. Use an explicit rolling restart of every
credential consumer after a synchronized secret-version change; no new
cluster-wide restart controller is necessary for the demonstrator.

For dual-key rotation: regenerate the inactive key, publish it as a new vault
secret version, wait for synchronization, roll consumers, verify real calls,
then invalidate the old key. Preserve the active-key selection in nonsecret
deployment state so a later Bicep run cannot overwrite it with an invalid key.
Ordinary provision retries must not regenerate keys or create unnecessary
secret versions; reconcile only on creation or explicit repair/rotation.
On failure, retain the previous valid key until recovery is verified.

Keyless model access is a later upstream-compatible improvement: add refreshable
Entra token support to **all** SDK and raw HTTP adapters and the deployed-mode
credential validator, then grant the appropriate least-privilege model data role
and test embeddings/chat/Responses/files with that identity. Only then disable
local key auth. Merely adding an RBAC role or exporting a short-lived token as
an API key is not a solution for the pinned release.

### Changing a model or endpoint later

The pinned embedding, reasoning and provider-files processes load the model
catalog at startup; embedding and reasoning cache clients by provider name.
Updating a ConfigMap or Secret alone is therefore **not** a hot reload. The
vector search/store processes can also read the catalog per request, so do not
rely on a mutable shared file changing atomically across every workload.

1. Deploy a new inference alias alongside the old one; retain the old deployment,
   endpoint and key through validation and rollback. Validate the candidate's
   actual APIs, generation policy and cost with synthetic requests first.
2. Render a versioned immutable catalog ConfigMap and update workload references.
   Roll catalog consumers using readiness probes and keep prior configuration
   and credentials available for rollback. With one replica per process, a
   restart can interrupt requests; temporarily adding replicas and draining
   in-flight requests can reduce downtime but cannot guarantee zero downtime.
   Do not assume the current unimplemented manifests already support this.
3. Coordinate provider-files and reasoning as a single cutover: file IDs are
   provider-account-specific, and Flow caches file references by provider name,
   deployment and other fields, **not endpoint**. For a different account use
   a new provider name (therefore a new derived key variable) and new catalog
   references, or use a tested safe cache invalidation procedure. Do not reuse
   old account file IDs. Both old and new credentials must be available to any
   deployed-mode pod whose catalog lists both providers. Drain or temporarily
   pause attachment requests across the change, then verify upload and
   file-backed reasoning end to end before retiring old resources.
4. For embeddings, retaining 3072 dimensions is necessary but not sufficient
   for semantic compatibility. Replacing the embedding model requires a new
   space/table, coordinated re-embedding and search cutover; do not mix vectors
   from different models in `ada3_large`. A same-model deployment move still
   needs an embedding/retrieval check. Database migration support for new spaces
   must be verified before promising a low-downtime switch.
5. Test rollback to the old catalog, endpoint and key before removing them.
   Changes to provider credentials, endpoint, deployment alias, API version or
   generation settings require coordinated restarts, not application-code
   modifications. Actual cutover interruption and attachment handling must be
   measured on the deployed version.

## 6. Implementation sequence

| Step | Changes and exit gate |
|---|---|
| 1. Resolve and validate | Extend shared settings/selected-environment loading for managed AI settings; verify target, stable AKS, provider registration, permissions, model lifecycle/API/SKU/quota and current network inventory read-only |
| 2. Extend Bicep | Add Foundry account/project and private connectivity; pass AI location independently; output only nonsecret account/project IDs, endpoints and deployment aliases |
| 3. Integrate lifecycle | Extend provision, validation/what-if and deployed-resource verification for account, project, deployments, private endpoint and DNS; include AI in confirmation, timeline, actionable failures and cleanup of cached outputs |
| 4. Deliver config | Render versioned nonsecret catalogs/settings; create ServiceAccount, SecretProviderClass and AI smoke Job; keep resolved settings out of committed environment-specific YAML |
| 5. Verify in AKS | Run the exact-image AI smoke Job with the same identity, CSI mounts, env names, catalog and provider adapters intended for Flow; record nonsecret results |
| 6. Wire applications later | Add references to the eventual Flow manifests and App-to-Flow config; run database-backed RAG and attachment acceptance before claiming EthelApp/EthelFlow work |
| 7. Document operations | Update README/help and architecture for confirmed read-only checks, billable provision, rotation and destructive teardown; retain confirmations and concise default output |

Use `AZURE_AI_MODE=managed` as the implementation priority. Preserve the
documented `existing`/`disabled` semantics without pretending they are already
implemented: unsupported modes must fail explicitly. Existing mode must not
create, rotate or delete externally owned accounts/keys and must validate the
same API/residency/connectivity contract. Disabled cannot pass AI readiness
while the selected App/Flow configuration requires model calls.

Persist model/version/alias/SKU/capacity, processing scope, API settings and
output/effort policy as nonsecret selected-environment settings. Store proposed
shared defaults in the existing ConfigMap mechanism. Settings/environment
allowlists, Bicep parameters and Kustomize rendering must agree.

Reconcile managed infrastructure idempotently; partial failure must say what
exists and how to retry. Do not rebuild AKS to add Foundry. Changing mode or
omitting a Bicep resource is not deletion in incremental deployment mode:
report retained managed resources and require explicit destructive cleanup.
Group teardown includes Foundry, deployments and private networking; soft-delete
and name reuse follow the service's current behavior, without automatic purge.

## 7. Verification and acceptance

### Local implementation gates

- Compile Bicep and test main/AI parameter propagation, distinct app/AI locations,
  resource graph ordering and absence of secret outputs.
- Add focused cases to the existing provisioning/diagnose/CLI tests for model
  selection, exact quota-name matching, residency/lifecycle rejection, managed
  versus external ownership, secure reruns, failures and cached-output cleanup.
- Render Kustomize and verify references, namespace/SA/federated-subject
  agreement, CSI volume plus secret synchronization, exact env names, catalog
  schema and 3072-dimensional space. Test missing credentials fail explicitly.
- Use [the repository validation workflow](../AGENTS.md). Lifecycle changes
  shared across commands warrant `bash tests/run.sh`; add only relevant heavy
  provisioning/diagnose checks for changed preview/quota paths. UI changes, if
  needed, use the specified terminal selection. Do not run full `--all` as a
  routine confidence check.

### Approved Azure execution gates

1. Review the exact selected group, model versions/SKUs, capacities, geography,
   model lifetime, private networking changes and estimated spend before
   confirmation. Include Private Link/DNS, cross-region transfer, model token
   usage, file storage and logging; no unsupported flat monthly AI total.
2. ARM validate/what-if must show no unexpected resource replacement or deletion.
   Deploy only after confirmation and permissions/quota gates pass.
3. Verify account, project and model deployment success, actual model versions/SKUs,
   approved private endpoint, DNS VNet links, disabled public access and expected
   vault-secret existence/version without printing the secret. Test project
   playground access from an appropriately connected client; document any
   unsupported private-network feature rather than exposing the account.
4. From an AKS Job, verify DNS returns private endpoint addresses, HTTPS works,
   and CSI/auth succeed. Exercise representative worker placement/node pools;
   pod existence alone is not network or API success. The external development
   shell is not expected to reach a private model endpoint; do not open public
   access to make its test pass.
5. Request embeddings through Flow's adapter; assert one finite 3072-element
   vector per input. Test the configured input bound and an over-limit failure.
6. Exercise normal and streamed chat, schema-constrained JSON, and a
   file-backed Responses request using the chosen output/effort policy.
   Upload a synthetic PDF and image via the configured Files path/purpose,
   verify their content is actually used, and delete provider files afterward.
   A successful Chat Completions call is not a proxy for these features.
7. Restart a consumer and prove access survives; rotate through the dual-key
   process and prove all consumers use the new key before retiring the old one.
   Check missing secret/wrong credentials and denied public access fail visibly
   without credential leakage. Test staged catalog/endpoint change, attachment
   handling and rollback; measure interruption. Keep provider-call tests out of
   readiness probes.
8. Once applications exist, run App -> private Flow -> embedding/store/search ->
   inference, plus PDF/image attachment journeys, with tenant `ethz`. Verify
   migrations/vector dimensions and cleanup test data. Report this gate as
   pending until those workloads are actually installed.

**Done means:** reproducible managed Foundry deployment plus real model calls
from AKS using the delivered configuration and credentials, verified after
restart. That alone is AI-platform readiness, not full application readiness;
the latter additionally requires the database-backed App/Flow acceptance above.

## References

- [Flow deployment contract](https://gitlab.com/ethz-ai-for-education/ethel/ethelflow/-/blob/ba14c73b38d3a4a7ced312b2894631cf7e8fd555/DEPLOYMENT.md)
- [App backend settings](https://gitlab.com/ethz-ai-for-education/ethel/ethelapp/-/blob/f9dd2ba7ba34bd91d0bdb48816a70a4c5b770aed/backend/settings.py)
- [Foundry private networking](https://learn.microsoft.com/azure/foundry/how-to/configure-private-link)
- [Foundry playgrounds](https://learn.microsoft.com/azure/foundry/concepts/concept-playgrounds)
- [Reasoning-model API support](https://learn.microsoft.com/azure/foundry/openai/how-to/reasoning)
- [Private endpoint DNS zones](https://learn.microsoft.com/azure/private-link/private-endpoint-dns#azure-services-dns-zone-configuration)
- [Azure OpenAI Responses API](https://learn.microsoft.com/azure/foundry/openai/how-to/responses)
- [Model capabilities and limits](https://learn.microsoft.com/azure/foundry/foundry-models/concepts/models-sold-directly-by-azure)
- [Deployment types and processing scope](https://learn.microsoft.com/azure/foundry/foundry-models/concepts/deployment-types)
- [AKS CSI secret synchronization and rotation](https://learn.microsoft.com/azure/aks/csi-secrets-store-configuration-options)
