# Foundry integration

`azethel provision` creates an `AIServices` account, the `ethel` project, two
model deployments, and a private endpoint. Only `managed` mode is supported.
The AI region is selected independently from the application region.

Public account access is disabled. The private endpoint uses the application
VNet's user subnet and linked `privatelink.openai.azure.com` DNS. Clients use
the normal OpenAI hostname for TLS, not an IP address or project URL.
Flow authenticates model requests with an account key from Key Vault.

The project organizes resources in the Portal; it does not deploy hosted
agents or tracing. Check model availability, quota, capacity, and SKU-specific
processing residency before provisioning. Private Link controls connectivity,
not processing location. See [architecture](architecture.md) for network boundaries.

## Model contract

[Shared settings](../config/settings.json) define model defaults; the
[runtime template](../k8s/templates/foundry-runtime.yaml.in) defines Flow's catalog.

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
3072-element embedding, and a completed Responses request. Verify chat,
retrieval, and attachments through App and Flow using the
[acceptance checklist](workload-runbook.md#acceptance). Do not substitute models
or global SKUs without review.

## Runtime credentials

1. Provision synchronizes the selected account key to Key Vault secret
   `ai-provider-api-key`, reusing an unchanged value. The key is passed through
   a private file, never a deployment output, azd setting, or CLI argument.
2. Deploy applies the `ethel-runtime` ServiceAccount, model catalog, and
   `ethelflow-ai-provider` SecretProviderClass. The
   [runtime renderer](../scripts/render-foundry-runtime.sh) can render these
   from a named environment for inspection without applying them.
3. Flow main, embedding, reasoning, and provider-files pods mount the CSI
   class using Workload Identity. CSI synchronizes Kubernetes Secret
   `ethel-ai-provider` / `api-key`; pods read it as
   `ETHELFLOW_PROVIDER_AZETHEL_API_KEY`. The catalog is mounted at
   `/etc/ethelflow/catalog.yaml`. App and system pods do not receive the key.

Key Vault read access is vault-scoped. Restrict namespace Secret reads and pod
create/exec permissions. Workload Identity authorizes vault access, not model calls.

## Rotation and model changes

### Rotate the account key

1. Save `AZURE_AI_ACTIVE_KEY` as the other valid selector (`key1` or `key2`)
   in the selected azd environment.
2. Confirm a `provision` reconcile to synchronize that key to Key Vault.
3. Wait for CSI synchronization, restart all four Flow key-consuming Deployments
   in namespace `ethel` (`ethelflow`, `embedding`, `reasoning`, `provider-files`),
   and verify real model calls. CSI does not refresh environment variables or
   cached clients.
4. Regenerate the old key only after successful verification.

Keep the old key valid throughout the change. Single-replica restarts can
interrupt requests.

### Change models or accounts

- Retain the previous endpoint, catalog, and key for rollback. Verify the new
  endpoints and APIs, then restart catalog consumers; there is no assumed hot reload.
- Provider file IDs are account-specific. Coordinate reasoning and
  provider-files changes, use a distinct provider name or tested cache
  invalidation, and verify upload, inference, and deletion before retiring an account.
- A new embedding model requires a new vector space and re-embedding, even
  with identical dimensions. Do not mix models in `ada3_large`.
