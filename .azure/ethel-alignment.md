# ETHEL alignment

The upstream demonstrator was reported as AKS Automatic with a dedicated
`Standard_D8as_v5` node, one App and 13 Flow deployments, Kustomize,
digest-pinned images and migration Jobs. It uses private PostgreSQL, ACR,
Azure OpenAI, Blob, Key Vault, Workload Identity/CSI and Azure Monitor. These
are comparison inputs, not verified upstream deployment state, sizing or
availability evidence.

## Intentional differences

| Upstream design | azEthel baseline |
|---|---|
| Terraform and private manifests | Self-contained azd/Bicep foundation and Kustomize-based shell rollout |
| Dedicated `Standard_D8as_v5` node | Smaller app node from [shared settings](../config/settings.json), separate from AKS-managed system/surge nodes |
| Managed Gateway with cert-manager | Managed `aksapp.io` DNS and TLS with explicit preview approval; no HTTP or customer-domain fallback in the CLI |
| Published images and internal promotion process | ACR builds from [reviewed source pins](../config/sources.json), verified digests, no GitOps or promotion controller |
| PostgreSQL auth details unconfirmed | Entra bootstrap plus password DSNs required by the pinned applications |
| Separate staging/production planned | One isolated dev/test environment, no production or HA claims |

## Open questions

- **Compatibility:** Which exact source and image pairs run upstream? What
  are the migration and rollback constraints? Can sanitized Kustomize,
  catalog, derivation and model settings be shared?
- **Capacity:** What are the observed per-process requests and limits, node
  overhead, PostgreSQL usage, peak concurrency and OCR load? Do not use
  participant counts as concurrency evidence.
- **Behavior:** Verify login, chat, retrieval, attachments, OCR, and the
  [synchronous chat timeout](deployment-plan.md#architecture-risk-synchronous-browser-chat)
  over public HTTPS. Verify repeat rollout and separately approved
  teardown/recreation before claiming the lifecycle is repeatable.
