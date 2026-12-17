# Foundry integration

`azethel provision` creates the Microsoft Foundry `AIServices` account,
`ethel` project, two model deployments, and private endpoint in the selected
azd resource group. Only `managed` mode is supported. Foundry has an
independently selected AI region; the private endpoint is in the application
VNet's user subnet. The account's public access is disabled. A linked
`privatelink.openai.azure.com` zone resolves the normal OpenAI hostname privately;
use that hostname for TLS, not an IP address or project URL.

The project is a portal organization surface, not a hosted agent or tracing
deployment. Portal visibility is not data-plane access. Private Link does not
change processing residency: Regional Standard and EU Data Zone processing
are not single-region guarantees. Verify the selected SKU, versions, quota,
capacity, and residency policy before provisioning.

## Request and credential paths

```mermaid
flowchart LR
    Operator["Operator"] -->|Confirm provision| Account["Foundry account<br/>embedding + reasoning deployments"]
    Operator -->|Synchronize selected account key| Vault["Key Vault<br/>ai-provider-api-key"]
    subgraph AKS["AKS / ethel"]
        SA["ethel-runtime ServiceAccount"]
        Identity["Runtime managed identity"]
        CSI["Key Vault CSI provider"]
        Flow["Opted-in Flow pods"]
        SA -->|OIDC federation| Identity
        Identity --> CSI
        CSI -->|Mount and sync Kubernetes Secret| Flow
    end
    Identity -->|Secrets User| Vault
    Vault --> CSI
    Flow -->|Normal OpenAI hostname<br/>API key over TLS| DNS["Linked private DNS"]
    DNS --> PE["Private endpoint<br/>application VNet"]
    PE -->|Private Link| Account
```

The DNS edge illustrates hostname resolution; the request goes from Flow to
the resolved private endpoint, not through the DNS service. The identity
authorizes Key Vault access; the model requests still use the account key.
The [architecture guide](architecture.md#deployed-target-architecture) shows
the wider application and network boundaries.

## Model contract

[Shared settings](../config/settings.json) hold the defaults; the
[runtime template](../k8s/templates/foundry-runtime.yaml.in) defines the pinned
Flow catalog:

| Purpose | Alias and default | Catalog contract |
|---|---|---|
| Embeddings | `ethel-embedding`, `text-embedding-3-large` v1, `Standard`, 10 capacity units | `ethz` tenant, `ada3_large` space/table, 3072 dimensions, `cl100k_base`, 8192 input tokens |
| Reasoning | `ethel-reasoning`, `gpt-5.4-mini` 2026-03-17, `DataZoneStandard`, 10 capacity units | Chat Completions for ordinary requests; Responses for provider-file inputs |

| Operation | Account endpoint path |
|---|---|
| Embeddings | `/openai/deployments/<embedding-alias>/embeddings?api-version=2025-04-01-preview` |
| Chat Completions | `/openai/deployments/<reasoning-alias>/chat/completions?api-version=2025-04-01-preview` |
| Responses | `/openai/v1/responses`, with the deployment alias as `model` |
| File upload/delete | `/openai/files` and `/openai/files/<id>` using `2025-04-01-preview`; upload purpose `assistants` |

The [dependency Job](../scripts/smoke-workload.py) checks private DNS, a
3072-element embedding, and a completed Responses request before the workload
rollout. That is not proof of streaming, structured output, or attachment
compatibility through the pinned App and Flow adapters. Check those paths with
the [browser acceptance checklist](workload-runbook.md#acceptance)
before calling the model integration accepted. Do not silently substitute a
model or global SKU.

## Runtime credentials

1. Provision synchronizes the selected account key to `ai-provider-api-key`
   in Key Vault through a private file. The value is not a deployment output,
   an azd setting, or a CLI argument. An unchanged value is reused.
2. The [read-only runtime renderer](../scripts/render-foundry-runtime.sh) reads nonsecret
   outputs from the explicitly named environment. It renders a catalog,
   `ethel-runtime` ServiceAccount and `ethelflow-ai-provider`
   SecretProviderClass. Rendering does not apply manifests or materialize a
   Kubernetes Secret. It is an optional inspection helper; `deploy` renders
   and applies its bindings as part of the workload release.
3. Opted-in Flow pods use Workload Identity and mount the CSI class, which
   synchronizes `ethel-ai-provider` / `api-key`. They read it through
   `secretKeyRef` as `ETHELFLOW_PROVIDER_AZETHEL_API_KEY` (derived from catalog
   provider `azethel`). Main, embedding, reasoning, and provider-files need
   the key. App and system pods do not. Flow uses the catalog at
   `/etc/ethelflow/catalog.yaml`.

The runtime identity's Key Vault read permission is vault-scoped; the pod
references are not per-secret Azure RBAC isolation. Restrict namespace Secret
reads and pod create/exec permissions. Keyless model authentication needs
refreshable token support in all pinned client paths; an RBAC role alone does
not replace the account key.

## Rotation and model changes

```mermaid
flowchart LR
    Select["Select other valid key<br/>in selected azd environment"] --> Provision["Confirm provision reconcile<br/>sync key to vault"]
    Provision --> Sync["Wait for CSI synchronization"]
    Sync --> Restart["Restart all opted-in Flow consumers"]
    Restart --> Verify["Verify real model calls"]
    Verify -->|Only after successful cutover| Regenerate["Regenerate old key"]
```

For rotation, save the other valid key selector (`AZURE_AI_ACTIVE_KEY=key1`
or `key2`) in the selected azd environment and run a separately confirmed
`provision` reconcile. Keep the old key valid until CSI synchronizes the new
version, then restart all opted-in Flow consumers and verify real calls.
CSI alone does not refresh environment variables or cached clients. Only
regenerate the old key after verifying the cutover. Single replicas may
interrupt requests during a restart.

Treat model and account changes as staged migrations:

- Keep the previous endpoint, catalog, and key available for rollback.
  Verify the candidate's actual endpoints and APIs, then restart catalog
  consumers; do not assume hot reload.
- Provider file IDs are account-specific. Coordinate reasoning and
  provider-files cutover, use a distinct provider name for a new account or
  a tested cache invalidation procedure, and recheck upload, file-backed
  inference, and deletion before retiring the old account.
- A different embedding model needs a new vector space and re-embedding,
  even at the same dimension. Do not mix embeddings from different models
  in `ada3_large`.
