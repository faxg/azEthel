# Foundry model endpoints for azEthel

**Status:** Foundry account/project/model/private-network provisioning and
secure Key Vault synchronization are implemented in Bicep and
`azethel provision`. The runtime template and environment-scoped renderer are
implemented. Read-only inspection on 2026-12-15 confirmed successful account,
project and model deployments plus an approved private endpoint in the current
environment. Model API compatibility, CSI delivery in a running pod, and
in-cluster calls remain unverified. This supplements
[the deployment architecture](../.azure/deployment-plan.md#7-foundry-provisioning-and-runtime).
The [workload deployment plan](workload-deployment-plan.md) sequences the
remaining implementation and acceptance gates.

## 1. Outcome and scope

Provision a Microsoft Foundry resource in the **selected azd environment's
existing resource group**, deploy the configured embedding and inference
models, and provide a private endpoint plus a namespace-scoped credential
handoff for future AKS workloads. Do not create a separate Foundry resource
group, replace AKS, or deploy Foundry-hosted agents.

Use the existing Bicep/azd lifecycle and Kustomize. Application/data and AI
locations each default to `swedencentral` in
[shared settings](../config/settings.json); either can be selected differently.
Honor saved choices; do not hardcode a region or the current group.

The private endpoint is reachable from the AKS VNet; only explicitly opted-in
EthelFlow pods should receive the provider credential, through a Kubernetes
Secret reference rather than a literal key. EthelApp calls EthelFlow rather
than the model directly, and system pods do not need the model key.

Full application installation, database bootstrap, ingress/TLS, workload
sizing and a model smoke-test Job remain separate work. No Flow pod currently
mounts the CSI secret or uses the model catalog. Full App/Flow acceptance
follows those workload changes.

## 2. Evidence and gaps

Source analysis used the exact commits in [sources.json](../config/sources.json):

- EthelApp `f9dd2ba7ba34bd91d0bdb48816a70a4c5b770aed`.
- EthelFlow `ba14c73b38d3a4a7ced312b2894631cf7e8fd555`.

| Area | Implemented state | Remaining validation |
|---|---|---|
| Resource graph | [Main Bicep](../infra/main.bicep) includes Foundry account/project, model deployments, private endpoint and safe outputs; current deployed-resource checks passed | Refresh availability/quota for changes; verify actual API behavior from workloads |
| AKS identity | OIDC, Workload Identity and Key Vault CSI rotation are enabled in [AKS Bicep](../infra/modules/aks.bicep); renderer creates `ethel-runtime` ServiceAccount and namespace-scoped SecretProviderClass | Apply from a connected cluster and test the CSI mount/synchronization |
| Federation | Runtime identity trusts `system:serviceaccount:ethel:ethel-runtime` | Confirm token exchange and vault read from an authorized pod |
| Secret access | `azethel provision` stores only the account key in Key Vault; runtime identity already has Key Vault Secrets User | Restrict Kubernetes create/exec/secret-read rights and verify no unrelated pod receives the key |
| Networking | [VNet](../infra/modules/network.bicep) connects the private endpoint via existing `aks-user` subnet and one linked OpenAI private DNS zone; PostgreSQL DNS is created only when PostgreSQL is enabled | Confirm subnet capacity/policy, endpoint approval, private DNS resolution and HTTPS from AKS |
| Workloads | [Kustomize base](../k8s/base/kustomization.yaml) contains namespace/settings/node pool; runtime renderer adds model catalog, ServiceAccount and SecretProviderClass | Wire exact Flow containers and add an independent model smoke test |
| Runtime auth | Pinned Flow reads provider API-key environment variables and sends `api-key` headers | Key delivery is required; Workload Identity is not a drop-in model-auth replacement |

### Read-only Azure snapshot

The latest 2026-12-15 review used saved default environment `ethel-smoke`,
currently targeting `rg-ethel-42bf35c5` in Sweden Central. It supersedes the
earlier snapshot of a different resource group. AKS is Running/Succeeded with
OIDC, Workload Identity, CSI, Azure CNI Overlay/Cilium and load-balancer egress.
The account/project and both configured model deployments exist; embeddings
and inference each report Succeeded with capacity 10. The private endpoint is
approved, and account public access remains disabled.

`./azethel validate --deployed` passed. Enabled metadata exists for the
`ai-provider-api-key` secret; its value was not read. No `ethel` namespace
exists, and ACR has no repositories, so this is platform provisioning evidence,
not CSI, private-DNS-from-pods or application acceptance. See the
[complete review](workload-deployment-plan.md#1-current-state-implementation-versus-evidence).

On 2026-12-15, read-only Sweden Central subscription model/usage listings
returned the following. These are catalog/quota observations, not API
compatibility evidence; the first two models were subsequently observed
deployed in the review above:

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

Implemented in `infra/modules/foundry.bicep`:

1. Create a uniquely named `Microsoft.CognitiveServices/accounts` resource,
   kind `AIServices`, SKU `S0`, with public access disabled and local key auth
   enabled. Create the lightweight child project `ethel` for portal
   organization and future testing. The project is not configured for tracing,
   and no separate project RBAC assignment is created here. EthelFlow calls the
   account's OpenAI endpoint and uses account deployments; do not add a
   hosted-agent capability host or agent subnet. Grant the deployment identity
   Cognitive Services OpenAI User at account scope; the AKS admin override does
   not change this recipient.
2. Deploy the configured embedding and inference model children sequentially.
   Defaults are Sweden Central `Standard` for `text-embedding-3-large` v1 and
   `DataZoneStandard` for the `gpt-5.4-mini` 2026-03-17 candidate. Each begins
   at 10 capacity units, subject to the live model's valid capacity range,
   quota and allocation; no throughput level is promised. Exact API
   compatibility with pinned Flow is still unverified.
3. Keep key-based local auth enabled for the pinned Flow adapters. No temporary
   public network exception is used.
4. Reuse the existing VNet and `aks-user` subnet for the private endpoint.
   This avoids a new subnet and VNet for the dev environment; the API-server
   and PostgreSQL subnets remain untouched because they are delegated. The
   current preflight does not measure free IPs or validate subnet policy;
   verify actual node/upgrade headroom and Azure policy before deployment.
5. After both model deployments finish, create the private endpoint in the
   VNet's region, targeting the Foundry account's `account` subresource. This
   avoids connecting while a model update has the account in `Accepted`.
   Create the project after the endpoint. Link `privatelink.openai.azure.com`
   to the AKS VNet for the configured OpenAI
   hostname. Add other Foundry DNS zones only if a workload uses those
   hostnames.
6. All pods, including later application nodes, resolve the normal account
   hostname to private IPs through CoreDNS/Azure DNS and connect on TCP 443.
   Preserve existing egress. Where restrictive policies exist, permit DNS
   UDP/TCP 53 to the cluster resolver and HTTPS to the endpoint IPs/subnet;
   include Key Vault and identity-service connectivity needed for CSI token
   exchange. No explicit NetworkPolicy is added by this implementation.

The deployment graph creates the resource, endpoint and DNS zone group. Live
endpoint approval, private DNS resolution and in-cluster HTTPS checks remain
unverified. A private endpoint secures connectivity, not authentication. Keep
HTTPS hostnames for TLS/SNI; never replace the catalog endpoint with an IP.
Foundry's resource location need not equal its resource group's location.

The project provides a portal organization surface but does not bypass network
isolation or itself collect EthelFlow traces. With public access disabled,
project playground data-plane testing requires a supported private connection
and DNS from the developer's browser/client; that path is not yet verified.
Control-plane visibility and project creation alone do not prove playground
or model API reachability.

Regional Standard processing follows the selected Azure **geography**, not a
single-region guarantee; Data Zone processing follows its data-zone boundary.
Private Link does not change processing residency. The proposed inference SKU
uses the EU Data Zone, not strictly Sweden-only processing. Verify policy and
terms before approving it; reject global processing by default.

## 5. Credential and Kubernetes configuration delivery

### Implemented handoff template: Key Vault -> CSI -> environment reference

The pinned [catalog loader](https://gitlab.com/ethz-ai-for-education/ethel/ethelflow/-/blob/ba14c73b38d3a4a7ced312b2894631cf7e8fd555/ethelflow/model_catalog.py)
derives the key variable from the **provider name**. With provider `azethel`,
the required name is `ETHELFLOW_PROVIDER_AZETHEL_API_KEY`; setting only
`AZURE_OPENAI_API_KEY` will not work.

1. After Bicep deployment, `azethel provision` fetches account key1 into a
   mode-700 temporary workspace, compares it with the existing
   `ai-provider-api-key` Key Vault secret, and writes it through a private file
   only when missing or changed. It is not emitted as output, saved in azd,
   passed as a command argument, baked into images or committed to YAML.
   Ordinary provision retries do not create new versions when key1 is unchanged.
2. `scripts/render-foundry-runtime.sh <azd-environment>` reads only the
   explicitly named environment's nonsecret outputs and renders
   `ethel-runtime` ServiceAccount, model-catalog ConfigMap and namespace-scoped
   Azure `SecretProviderClass`. It does not create pods or materialize the
   synchronized Kubernetes Secret.
3. The ServiceAccount uses the existing federated subject
   `system:serviceaccount:ethel:ethel-runtime` and runtime client ID. The
   SecretProviderClass reads `ai-provider-api-key` from Key Vault and
   synchronizes it to Opaque Secret `ethel-ai-provider`, key `api-key`.
4. Each authorized Flow pod must mount the CSI volume and use explicit
   `env[].valueFrom.secretKeyRef` to map `api-key` to
   `ETHELFLOW_PROVIDER_AZETHEL_API_KEY`. The manifest contains references, not
   credentials. CSI synchronization requires a mounting pod; handle startup
   ordering and do not assume the Secret exists before the first mount.
5. Mount the rendered catalog read-only at `/etc/ethelflow/catalog.yaml` and
   set `ETHELFLOW_MODEL_CATALOG_PATH`. The derivation registry, other Flow
   settings and `ETHELFLOW_RUNTIME_MODE=deployed` still need wiring in the
   future workload manifests.
6. Inject the provider key into Flow main, embedding, reasoning and
   provider-files. **Main requires every catalog provider key at startup** even
   though it delegates model work. Other baseline workers need their own
   documented config, not automatically the model key. Mount the same catalog
   for vector consumers and version-matched migrations as required.
7. EthelApp does not receive the model key. When app workloads are added, it
   uses `CHATAPI_BASE_URL` and the separate application-to-Flow credential;
   never send provider keys to browser-side configuration.

An env file is unnecessary: the pinned code reads process environment variables,
not an arbitrary mounted provider-key file. CSI plus `secretKeyRef` avoids an
entrypoint wrapper. Restrict Kubernetes Secret read/pod-create/exec privileges;
Secret encoding is not access control. The existing runtime identity has
vault-wide read access, so this is not per-process isolation at the vault layer.
The eventual pod manifest must opt in explicitly; the runtime renderer does
not broadcast a key to other namespaces or system pods.

For another namespace, explicitly create its ServiceAccount, federated subject
and SecretProviderClass; Kubernetes Secrets cannot be referenced cross-namespace.
New workloads using this contract can access the same endpoint without changing
the AKS/node identities or granting model access to the kubelet.

### Rotation and future keyless auth

CSI autorotation updates mounted files/synchronized Secrets, **not environment
variables or cached clients**. Use an explicit rolling restart of every
credential consumer after a synchronized secret-version change; no new
cluster-wide restart controller is necessary for the demonstrator.

`AZURE_AI_ACTIVE_KEY` selects account `key1` or `key2` and defaults to `key1`.
To rotate, set the selected azd environment to the currently valid inactive
key, then run the confirmed `azethel provision` reconcile. It updates the
Key Vault value only when it differs. Wait for CSI synchronization, explicitly
restart all credential consumers, verify real calls, then regenerate the old
key. Keep the new selector saved so later provision runs do not restore the old
key. For the next rotation, switch back only after that key has been renewed.
The provision command still reconciles infrastructure; there is no standalone
key-rotation command. On failure, retain the previous valid key until recovery
is verified.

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
   The current runtime template has no rollout automation; validate the
   workload-specific rolling strategy before relying on it.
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

| Step | Current state |
|---|---|
| 1. Settings | Implemented: shared defaults, selected azd settings and independent AI region. `diagnose` does not query model lifecycle, API support or quota. |
| 2. Bicep | Implemented: account/project, model deployments, existing-VNet private endpoint/DNS and nonsecret outputs. Live resource deployment confirmed on 2026-12-15; in-pod networking remains unverified. |
| 3. Provision lifecycle | Implemented: confirmation, AI settings persistence, ARM validation, resource checks and secure Key Vault key synchronization. Live model availability and endpoint acceptance remain unverified. |
| 4. Runtime config | Implemented: renderer creates the nonsecret model catalog, ServiceAccount and SecretProviderClass. It does not create workload pods or a smoke Job. |
| 5. Verify in AKS | Pending: test CSI secret sync, private DNS/HTTPS, embeddings, chat, Responses and Files from an authorized pod. |
| 6. Wire applications | Pending: add Flow pod mounts/secret references and App-to-Flow configuration; run database-backed RAG and attachment acceptance. |
| 7. Document operations | Implemented: README, CLI help and deployment plan describe billable provision, runtime handoff, rotation caveats and destructive teardown. |

`AZURE_AI_MODE=managed` is the only mode supported by `provision`; `existing`
and `disabled` fail explicitly. The current model and capacity are repository
defaults that may be changed in `config/settings.json` or overridden in the
selected azd environment. `AZURE_AI_ACTIVE_KEY` defaults to `key1` and accepts
`key1` or `key2` for staged rotation. Verify availability, quota, API/file
compatibility and data processing scope before deploying a changed selection.

Persist model/version/alias/SKU/capacity as nonsecret selected-environment
settings. The current catalog fixes API versions and effort/output defaults in
the rendered template; confirm those settings with the pinned Flow adapters
before enabling the workloads.

Reconcile managed infrastructure idempotently; partial failure must say what
exists and how to retry. Do not rebuild AKS to add Foundry. Changing mode or
omitting a Bicep resource is not deletion in incremental deployment mode:
report retained managed resources and require explicit destructive cleanup.
Group teardown includes Foundry, deployments and private networking; soft-delete
and name reuse follow the service's current behavior, without automatic purge.

## 7. Verification and acceptance

### Local implementation gates

- Compile Bicep and test main/AI parameter propagation, distinct app/AI
  locations, resource graph and absence of secret outputs.
- Test provision confirmation, selected settings, secure key synchronization
  and idempotent retries. Dynamic quota/model discovery is not implemented and
  must not be reported as a successful preflight.
- Render the runtime resources and inspect the namespace, ServiceAccount,
  SecretProviderClass, exact env var name and model catalog. Verify the CSI
  mount and API calls only after an authorized workload is deployed.
- Use [the repository validation workflow](../AGENTS.md) and stop after the
  focused checks pass. Do not run the full suite as a routine confidence check.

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
