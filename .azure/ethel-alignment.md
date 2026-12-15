# ETHEL alignment and open questions

Updated 2026-12-07. Based on Stefan's reported demonstrator setup, the public
source contracts, and public Git tags. No follow-up or private deployment
artifacts received. Keep this log current as answers arrive.

**Reported ETHEL baseline:** AKS Automatic with one dedicated
`Standard_D8as_v5` app node plus managed system/surge capacity; one App and 13
Flow deployments at one replica each; managed Gateway/HTTPRoute; PostgreSQL
Flexible Server, ACR, Azure OpenAI, Blob Storage, Key Vault, Workload Identity/CSI,
VNet, Azure Monitor and Log Analytics. Use Kustomize, digest pins and
version-matched migration Jobs. The reported 600+ participants are not a
concurrency or availability baseline.

## Intentional deviations

| ETHEL | azEthel | Why |
|---|---|---|
| Terraform | Clean Bicep via `azd` | Self-contained Azure install without ETHEL's private IaC |
| Reported `Standard_D8as_v5` app node | `Standard_D2as_v6` app node | Smaller demonstrator default; restricted in Switzerland North for the tested subscription. Verify SKU access, quota and workload sizing. |
| cert-manager TLS; hostname setup unconfirmed | AKS-managed `aksapp.io` DNS and TLS when preview is explicitly accepted and available; otherwise customer hostname and cert-manager | No customer domain to provision on the managed path |
| PostgreSQL authentication details unconfirmed | Password auth enabled alongside Entra, with the bootstrap administrator Entra-backed | Both pinned source contracts require password DSNs; no Entra-token DSN support was found |
| Tested ACR images, private manifest Git and manual preview/apply; Flux planned | Fetch and build user-selected App and Flow refs, deploy by digest, record commits and digests | Simple standalone redeploy; no promotion workflow or Flux in v1 |
| Separate staging/production planned | One isolated, disposable demonstrator | No production or HA claims |
| Internal operator workflow | Bash + Gum commands composing native tools and jq directly | Reuse Gum's UX without a custom worker/build; explicit approximate pricing and shell-native regression tests |

## Open questions

| Topic | What to confirm |
|---|---|
| Gateway | Exact class/version, DNS and cert-manager issuer, health probe, upload limits, observed proxy/LB timeout and browser behavior after a late response. [Architecture risk](deployment-plan.md#architecture-risk-synchronous-browser-chat): public chat is synchronous. Characterize it; route application redesign upstream. |
| Release pair | Confirm deployed source tags **and** image digests, compatible App/Flow combinations, migration/rollback rules, and the FS27 release convention. The two public Nov 22 tags match our pinned commits, not necessarily running images. |
| Sizing | Obtain sanitized node pool constraints, per-workload requests/limits, peak concurrency, OCR usage, PostgreSQL SKU/version and connection counts, and monthly cost including system/surge nodes. |
| Configuration | Obtain shareable model catalog, derivation registry, document-processing settings, service dependencies, and model names/API/SKUs/regions. Confirm a real embeddings and reasoning journey. |
| Bootstrap and identity | Verified against the pinned App source: internal mode uses the fixed `ethelapp_admin` login; there is no default password. The operator supplies its password via Key Vault and the bootstrap script's secret-file interface; reruns preserve the password unless reset is explicit. OIDC mode requires attended promotion of an existing account and creates no password. Still confirm PostgreSQL roles and checkpoint-DDL exception, Key Vault/CSI secret scopes and rotation, EthelFlow API-key bootstrap, and end-to-end rerun behavior. PostgreSQL must allow password auth for these pinned sources; review this against ETHEL's operating policy. |
| References | Ask for sanitized Kustomize manifests and operating notes, plus permission to reuse them. Do not copy private overlays or credentials. |
| No-domain install | Verify the managed Gateway CRDs and managed-domain preview for the existing cluster. For the first CLI test, block workload deployment if managed HTTPS cannot be enabled; customer-domain support is a separately scoped fallback. See the [workload plan](../docs/workload-deployment-plan.md). |

## Best-effort decisions for the next test

- For the tested subscription, use Sweden Central as the application and AI
  region defaults, independently configurable. The
  [regional research](deployment-plan.md#2026-12-07-regional-and-application-research)
  records historical constraints; the [AI model review](../docs/foundry-deployment-plan.md#2-evidence-and-gaps)
  contains newer model evidence. Verify each operator's availability and quota.
- Start the future demonstrator catalog from the pinned public example's
  `ethz` tenant and `ada3_large` embedding space, and the pinned public
  derivation registry's extraction/chunking/embedding profiles. Start with the
  newer Sweden Central inference candidate in the AI plan, not an assumed
  replacement for ETHEL's deployment; validate exact APIs, file inputs and
  model-specific parameters before using it.
- The Flow migration uses a 3072-dimensional half-precision HNSW expression
  index. Allowlist `vector` and `uuid-ossp` and verify the extensions and
  migration on the selected PostgreSQL server. The published contract describes separate
  migration and runtime roles, with a temporary checkpoint-DDL exception for
  one first-start main replica. Role grants and secure handoff are still to be
  implemented and tested.
- Use the source's documented timeout budgets as test inputs, not evidence that
  a public Gateway path supports them. Do not assign arbitrary per-process
  requests or claim the two-vCPU candidate can host the application without
  measurement.
