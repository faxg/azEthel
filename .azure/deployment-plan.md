# Ethel on Azure: AKS Deployment Plan

> **Status:** Architecture approved; development tooling implemented and locally
> validated. The Codespaces/Dev Container installs Azure/Kubernetes tools and Go;
> post-create setup builds/tests the Bubble Tea UI and validates the Bash/Gum CLI.
> Source checks, azd/Bicep
> foundation, staged PostgreSQL secret parameter, Kustomize namespace/static
> app-node pool, Foundry Bicep/provision integration, secure Key Vault key
> synchronization, and a scoped Kubernetes runtime renderer exist. No live
> Foundry deployment, model/API compatibility test, in-cluster AI call, complete
> application workload, database-role bootstrap, or successful end-to-end
> infrastructure lifecycle has been verified.
>
> **Target:** Development/demonstrator, not production HA  
> **Lifecycle:** Bash + Gum CLI, `azd` and clean Bicep, with Kustomize for workloads
> **ETHEL alignment:** See the [open questions and deviations log](ethel-alignment.md).

Application and AI regions each default to Sweden Central; either can be changed.
The default application node is `Standard_D2as_v6` (2 vCPUs / 8 GiB). It was
restricted in Switzerland North for the tested subscription. Verify SKU
availability and quota in the selected region before provisioning. CLI operations use
Bash/Gum and native tools directly; the separate Bubble Tea UI reuses their
shell commands and setup helpers. This plan includes the current development
checkpoint and Codespaces handoff.

## Current implementation and Codespaces handoff

This section is the authoritative resume checkpoint, consolidated from the
former development handoff. The numbered architecture sections below describe
the target; planned behavior is not evidence that a deployment path exists.

### Provisioning identity Key Vault access change

**Status:** Planning; approval required before implementation. This is a local
code change only; no Azure deployment or resource changes are authorized by
this plan.

The shared vault uses Azure RBAC, but the Bicep role assignments currently cover
managed identities, not the verified identity running provisioning. The CLI
needs that identity to list, read, and set PostgreSQL secrets.

1. Pass the verified provisioning principal and its type through the existing
  deployment parameter flow, without storing credentials or granting access
  to an unverified identity.
2. Grant the required built-in secret role at the vault scope, accounting for
  existing role assignments and deployment identity permissions. Preserve
  the existing managed identity roles and explicit repair path.
3. Ensure retries of an existing deployment do not fail before the role can be
  established, and handle bounded RBAC propagation without hiding network or
  other authorization failures or replacing an existing secret.
4. Add focused Bicep compilation and mocked provisioning tests for user and
  service principals, first deployment, existing assignments, retry and
  propagation. Run the relevant provisioning fast and heavy checks.

Target context remains the selected azd environment and subscription; no new
infrastructure deployment, resource quota consumption, or live validation is
part of this change. A later deployment requires separate review and approval.

### Basic infrastructure lifecycle implementation

Scope: implement and locally verify infrastructure lifecycle commands using
current CLI/environment/default settings and the existing Bicep graph. This is
not authorization to deploy or remove live Azure resources.

1. **Validate before mutation:** `azethel validate` compiles Bicep and performs
   Azure resource-group provider validation with effective settings and an inert
   password placeholder. Provisioning uses the same validation gate, verifies
   matching Azure CLI/azd principals, and aligns azd's process target/settings
   with the selected environment before mutation.
   `provision --create-resource-group` can target `rg-<prefix>` (default
   `rg-ethel`), creating it after confirmation if absent, then applying the
   same provider validation gate before deploying infrastructure. Provision
   stops on known compute quota shortfalls and warns if quota cannot be verified.
2. **Provision in dependency order:** networking/DNS and shared services complete
   before dependent identities/RBAC; AKS waits for these modules, federation
   waits for its OIDC issuer, and PostgreSQL waits for networking and its bootstrap
   identity. When needed, the core deployment completes before secret generation/
   storage; only then does the PostgreSQL-enabled deployment run. Existing
   credentials are reused, not silently rotated.
3. **Verify deployed resources:** provision checks completed module deployments
   and live resource existence/provisioning state before reporting completion.
   `azethel validate --deployed` repeats these checks without changing Azure
   resources. If interactive target setup is needed, it saves local settings
   only after confirmation and never creates a group. Validation follows
   the saved PostgreSQL omission setting unless explicitly overridden. These
   checks are not application health or full configuration-drift validation.
4. **Deprovision deliberately:** `azethel deprovision` shows the exact group and
   subscription and requires typed group confirmation (or explicit `--yes` for
   automation). Azure orders group resource removal. Only verified group absence
   allows clearing cached outputs/secret references; environment/settings persist.
   All resources/data in that group are in scope, including unrelated resources.
   No purge by default. CLI `--purge` attempts permanent deletion only for
   matching, unprotected soft-deleted Key Vaults. Retained vault names and
   external resources/backups need review.
5. **Expose the lifecycle:** the UI offers deployed validation after provisioning;
   destructive cleanup is Home-only, outside Guided setup, and uses the same
   shell-owned confirmation/operations. CLI help/completion document the commands.

Local regression tests and Bicep compilation cover this implementation; no live
successful lifecycle or service acceptance is claimed.
The next operator gate is an explicitly approved cycle in a dedicated disposable
resource group, including missing permissions, retries, PostgreSQL omission and
soft-delete/name-reuse behavior.

**2026-12-07 live evidence (read-only):** The former group was deleted on
December 3, so ARM deployment records were unavailable. Azure Activity Log
confirmed the API-subnet delegation failure, an
`aks-managed-azure-monitor-logs` Helm readiness timeout, and cancellation
of a later AKS write after group deletion began. `Microsoft.PolicyInsights`
is now registered. The reason the monitoring extension failed to become
ready is not established. Do not treat a longer local wait as a fix.
Switzerland North currently reports `NotAvailableForSubscription` for the
configured app-node SKU and the checked small D-series alternatives, despite
positive regional quota. Obtain SKU access, use another eligible subscription,
or select an eligible alternative region before the manual run; use a fresh
azd environment to avoid references into the deleted group.

### 2026-12-07 regional and application research

Read-only checks used the then-current subscription; they did not change Azure
resources, context, or azd settings. Availability and quotas can change and
neither guarantees allocation.

- **Application node:** all 216 listed D/E candidates with at most eight
  vCPUs and at least 8 GiB carried `NotAvailableForSubscription` location
  restrictions in Switzerland North. Among unrestricted x64 candidates within
  that size range, only GPU or very large-memory machines appeared; these are
  not cost-effective demonstrator choices. Sweden Central listed the existing
  `Standard_D2as_v6` (2 vCPUs, 8 GiB) without restrictions. Its family and
  regional quota were each 0 used of 10 vCPUs. This only checks the app-node
  family and regional quota, not AKS-managed system or surge capacity. The
  public Linux pay-as-you-go meter was USD 0.097/hour (about USD 70.81 for
  730 hours), excluding disks, networking and other services. Actual workload
  fit remains unmeasured.
- **PostgreSQL:** both regions' Flexible Server capability listings included
  PostgreSQL 16, `Standard_B1ms` (1 vCPU, 2 GiB), `Standard_B2ms`
  (2 vCPUs, 8 GiB), and the configured `Standard_D2s_v3` GeneralPurpose
  SKU (2 vCPUs, 8 GiB). B1ms is the smallest listed option, not a proven fit
  for 13 processes, migrations and vector indexing. Keep D2s_v3 for the first
  smoke test; B2ms/Burstable is an optional cost-sensitive experiment after
  reviewing CPU-credit and performance tradeoffs. The built-in estimator does
  not price burstable PostgreSQL. Listings do not establish deployment
  capacity, PostgreSQL service quota, extension compatibility or performance.
  At the time of the check, Sweden Central's Dsv3 compute meter was USD
  0.08976/vCPU-hour (about USD 131.05 for two vCPUs and 730 hours), plus
  storage and other charges.
- **AI:** Switzerland North's subscription model catalog listed regional
  `Standard` deployments of `text-embedding-3-large` version `1` and
  `gpt-4.1-mini` version `2025-04-14`; the matching usage entries showed
  0/350 and 0/200 quota units respectively. GPT-4.1 is another listed regional
  candidate (0/50 quota units). These are candidates, not an implemented
  selection or proof of deployability, exact API/file compatibility, or
  sufficient throughput. Sweden Central also listed these models and EU
  Data Zone options. This is historical evidence; the updated
  [Sweden Central model review](../docs/foundry-deployment-plan.md#2-evidence-and-gaps)
  supersedes the former Switzerland North preference. Avoid global processing
  for the default residency profile.
- **Residency:** [Microsoft's deployment-type guidance](https://learn.microsoft.com/azure/foundry/foundry-models/concepts/deployment-types)
  describes `Standard` processing within the selected Azure **geography**,
  potentially across its regions; it does not guarantee a single region.
  An EU Data Zone is a distinct processing scope. Verify the selected
  deployment's current service terms and any stricter Swiss-only requirement.
- **Source-backed application choices:** the pinned Flow
  [example catalog](https://gitlab.com/ethz-ai-for-education/ethel/ethelflow/-/blob/ba14c73b38d3a4a7ced312b2894631cf7e8fd555/infra/model-catalog.example.yaml)
  supplies an `ethz` tenant and an `ada3_large` space using
  `text-embedding-3-large`, `cl100k_base`, 8192 input tokens and 3072
  dimensions. The pinned
  [derivation registry](https://gitlab.com/ethz-ai-for-education/ethel/ethelflow/-/blob/ba14c73b38d3a4a7ced312b2894631cf7e8fd555/k8s/derivation_registry.yaml)
  documents text extraction, chunking and embedding profiles. Use them as
  starting points, not deployable configuration: endpoint, deployment names,
  provider capabilities and model-specific output/effort settings still need
  validation. The pinned
  [migration](https://gitlab.com/ethz-ai-for-education/ethel/ethelflow/-/blob/ba14c73b38d3a4a7ced312b2894631cf7e8fd555/alembic/versions/d0ba8ffdd976_create_embedding_tables_from_model_catalog.py)
  uses a `halfvec(3072)` HNSW expression index. Azure PostgreSQL requires
  `vector` on the extension allowlist before installation; verify the installed
  extension version supports this migration.
- **Remaining application gates:** model Responses/files and structured-output
  behavior, provider secrets, separate migration/runtime roles and the
  checkpoint-DDL exception, secure API-key handoff, hostname/TLS and observed
  timeout behavior still need live verification. Per-process resource requests
  and limits are not measured; a 2-vCPU node is an infrastructure smoke-test
  candidate, not an application capacity claim. Foundry, workload manifests,
  bootstrap and deployment orchestration remain unimplemented.

For the next approved infrastructure-only smoke test, use a fresh azd
environment and follow the [CLI walkthrough](../README.md#cli-walkthrough):
save a dedicated group target, run preflight and validation in Sweden Central,
and review the estimate before provisioning. Sweden Central is the shared
application default, not a guarantee of subscription capacity. Do not apply
the application overlay or infer that infrastructure success validates the
application.

### Diagnose preflight redesign (approved; local validation complete)

`diagnose` checks whether the selected infrastructure automation can proceed
with its effective defaults and target; it does not claim that workloads exist
or that a deployment is guaranteed to succeed.

1. Check required local tools, compilable infrastructure and valid selected
   settings first; skip dependent online work when local prerequisites fail.
2. Verify the selected azd environment and Azure CLI/azd target, plausible
   reachable refs, and essential regional SKU/quota prerequisites. Use the same
   settings and PostgreSQL selection as provisioning; do not require a
   credential that automation creates internally.
3. Use Azure CLI resource-group what-if with provider validation, the compiled
   template, selected settings and an inert temporary password placeholder.
   The selected azd environment must name an existing resource group. This
   avoids azd preview's environment/resource-group setup and hooks; it does not
   execute provisioning, mutate the azd environment, or expose secrets.
4. Report actionable blockers with links and a concise passing count. Remove
   fixed failures for unimplemented application functionality from preflight;
   keep those gaps prominently documented and never imply that infrastructure
   preflight means the application can be deployed successfully.
5. Deterministic tests cover a green preflight, local-first gating, invalid
   targets, quota/refs/preview failures, omitted PostgreSQL, secure defaults,
   output, matching Azure CLI/azd principals, and absence of state-changing
   calls. Manual Azure validation remains pending; no resources were deployed.

Green means the performed prerequisite checks passed, not that ARM what-if
predicts allocation, permissions outside its scope, secret data-plane access,
or successful application deployment. `diagnose` does not bypass billing
confirmation or grant permissions.

### Verified checkpoint

- **Repository:** [faxg/azEthel](https://github.com/faxg/azEthel), branch `main`.
  The current Dev Container image has not been built or accepted. Commit and
  push intended changes before rebuilding the Codespace.
- **CLI:** `diagnose`, `refs`, `estimate`, and raw `az`/`azd` passthrough use a
  Bash + Gum public entry point. Gum supplies CLI report formatting, static
  summary tables and animated progress. With no arguments, the CLI shows help.
  `menu` and its `ui` alias open a separately built Bubble Tea full-screen UI
  with a guided sequence and direct task access. Sourced Bash handlers own
  bounded tool execution, refs, readiness and all Azure setup operations.
  jq checks structured responses and computes explicitly approximate prices.
  Pricing runs only through `estimate`, never implicitly through `diagnose`.
  Shell completion, version reporting and `--output json` remain available.
  Raw passthrough output and exit codes are preserved.
  `diagnose` returns nonzero for FAIL or UNKNOWN results.
- **Terminal UI:** Bubble Tea renders the alternate screen and routes selection,
  text input and explicit confirmation prompts to the existing shell helpers
  over a private Unix socket in a mode-700 temporary directory. Native Azure
  sign-in releases the terminal to the installed tool and resumes the UI after
  completion. Long-running commands report progress and bounded log output
  without clearing the screen; cancellation terminates the child process group,
  cleans temporary CLI state and never claims to roll back completed Azure
  operations. Provisioning is unavailable until readiness passes in the current
  UI session and receives a second, explicit confirmation. Application
  deployment is explicitly marked not implemented.
- **Developer environment:** the shared
  [devcontainer configuration](../.devcontainer/devcontainer.json) and
  [Dockerfile](../.devcontainer/Dockerfile) use a digest-pinned general-purpose
  Microsoft Bookworm image. Exact-version Features install Go 1.27.4,
  Azure CLI/Bicep, azd,
  and kubectl; the Dockerfile adds checksum-verified Azure kubelogin and
  Gum 2.0.2, plus jq, curl, coreutils, ShellCheck and Bats-core.
  Helm and Minikube are disabled. The automatic
  [post-create hook](../.devcontainer/setup.sh) lints the composed shell
  application, builds/tests the Bubble Tea UI, runs fast Bats/terminal tests, and
  smoke-tests CLI help and version as `vscode`.
  `waitFor: postCreateCommand` prevents attachment before setup completes.
  No manual setup, activation, Python feature, or venv is needed.
  Azure CLI may retain its own installer-managed Python runtime.
- **Portable invocation:** use `./azethel` from the repository root. Bash and
  jq provide command flow and structured data; Gum owns CLI presentation.
  Go 1.26+ and Bubble Tea build the standalone UI binary explicitly with
  `bash scripts/build-tui.sh`; no compilation/download happens on launch.
  The UI uses a local prompt bridge, not a second implementation of Azure
  operations. Missing UI builds fail with an actionable build command.
  Source pins and build contracts live in `config/sources.json`.
- **Isolation:** image installation runs as root; development runs as the
  non-root `vscode` user, with `sudo` available. The restricted build context
  excludes host environments, Git history, and local configuration. No
  privileged mode, host Docker socket, or host credential-directory mounts are
  configured. Native `~/.azure` and `~/.azd` caches use separate
  `${devcontainerId}`-scoped named volumes with private `vscode`-owned mount
  directories. This preserves native state while those volumes are retained,
  without storing credentials in the checkout; new/full-rebuilt Codespaces,
  volume pruning, expiry or tenant policy can require reauthentication.
  Container-rebuild persistence remains a manual acceptance gate.
  The menu supports tenant-aware native sign-in and confirmed selection of
  subscription, tenant, resource group and azd environment, with optional
  resource-group creation after confirmation and `rg-azethel` as the suggested
  name. `diagnose` remains read-only and requires the group to exist for what-if.
  Startup does not sign in, register providers,
  provision resources, or apply manifests.
- **Validation gate:** post-create setup uses `bash tests/run.sh` for composed
  ShellCheck analysis, focused Go UI tests/build, and fast Bats CLI/domain/PTY
  tests. Full acceptance uses `bash tests/run.sh --all`. Local validation does not
  validate the Dev Container image:
  a fresh build, automatic setup in that image, and its complete acceptance
  gate remain pending. ARM64 and hosted Codespaces acceptance remain unverified.
- **Infrastructure:** `azure.yaml` is infrastructure-only and references
  `infra/main.bicep`. Its network, shared resources, identities, AKS, and
  optional PostgreSQL modules are connected. `azethel provision` manages
  Key Vault/AKS, secure administrator credential generation/reuse, and
  PostgreSQL ordering internally. PostgreSQL defaults on, with
  `--skip-postgres` for core-only infrastructure. Compilation is not live
  validation of permissions, ordering, regional support, or allocation.
- **Kubernetes:** only the namespace and static app-node pool are present.
  Rendering the overlay is safe; applying it is not an application rollout
  and can allocate a billable `Standard_D2as_v6` node.
- **Not implemented:** live Foundry deployment and model/API compatibility
  verification, App/Flow workload manifests and their CSI mounts/secret
  references, secure database/application bootstrap,
  source-image build/deploy hooks, `azethel up`, a Deploy to Azure button,
  and successful end-to-end application smoke tests.

### Shell-first CLI and full-screen TUI

The CLI removes the private Go worker in favor of direct Bash/Gum composition
with existing command-line tools. The separate Bubble Tea full-screen UI
provides guided navigation and prompt handling, and delegates all command and
Azure setup work to those existing shell helpers. The following policy governs
intentional changes rather than requiring exact reproduction of the former
implementation.

Refactoring policy:

- Prefer a simple, maintainable target design over strict compatibility.
  Breaking command, schema, output, and calculation changes are allowed when
  justified; current code and tests are references, not an immutable contract.
- Retain, adapt, or retire tests according to intended behavior. Explain
  removed coverage; do not weaken assertions merely to conceal a failure.
- Pricing may be explicitly approximate and partial, using jq arithmetic.
  Exact-decimal parity is not required; do not add bc or a special jq build
  solely to emulate the old worker. Define rounding and test realistic
  examples with suitable tolerances. Invalid or ambiguous prices remain
  UNKNOWN, not a zero or an invented total.
- Prefer explicit command responsibilities: diagnose for readiness, refs for
  source verification, estimate for pricing. Diagnose no longer performs
  implicit price lookups or staged worker/pricing requests.
- Preserve confidentiality, read-only checks, bounded execution, raw
  passthrough integrity, and honest reporting of unverified prerequisites.
  Do not duplicate Azure operations or domain validation in the TUI.
- Keep screen updates stable, bound captured output, terminate the task process
  group on cancellation, and clearly state that completed Azure mutations
  cannot be rolled back by UI cancellation.
- Log meaningful implementation changes here: status/date, affected area,
  old/new behavior, rationale/tradeoffs, tests added/adapted/retired, actual
  verification, and remaining limitations. Report breaking changes and
  outstanding decisions at delivery.

#### CLI refactoring change log

| Date | Status | Change | Rationale / verification |
|---|---|---|---|
| 2026-12-03 | Planning policy updated | Replace parity-at-all-costs with explicit target behavior and documented breaking changes. | Avoid preserving complexity solely for old tests; no runtime or test changes made. |
| 2026-12-03 | Implemented | Replace the Go worker/JSON request protocol with sourced Bash handlers and jq response filters. | No custom worker, build, Go dependency, or alternate runtime path; shell-native CLI/domain tests replace Go-specific tests. |
| 2026-12-03 | Implemented | Use explicitly approximate jq pricing without a mandatory decimal toolchain. | Floating-point results are planning estimates, not exact billing amounts; exact-decimal implementation-specific assertions are retired in favor of realistic calculations and invalid/ambiguous response tests. |
| 2026-12-03 | Implemented | Mark cost JSON `approximate: true`; round displayed amounts to nearest cent and the subtotal from unrounded amounts. | VM matching uses `armSkuName`. PostgreSQL compute maps D-series to GeneralPurpose and E-series to MemoryOptimized only, with exact mapped product selection; other families/tier mismatches remain UNKNOWN. Supported parsing bounds are 1-256 cores and version numbers 1-99. Numeric representations over 128 characters, exponents outside -100 to 100, or monetary values/subtotals above USD 1e12 are rejected. |
| 2026-12-03 | Implemented | Bound pricing to one 120-second deadline with trusted-host HTTP validation. | Up to 20 pages per lookup, five-hop redirect chains and 8 MiB aggregate response bodies per lookup (at most 56 MiB across seven lookups). Expiry stops requests and returns all-UNKNOWN pricing without a subtotal; failed or ambiguous service lookups otherwise leave genuine partial prices available. Clock/HTTP fixtures test budgets, pagination, redirects, failures and numeric edge cases without long sleeps. |
| 2026-12-03 | Implemented | Make estimate the sole pricing command; remove implicit diagnose pricing. | Removes staged price/report choreography. The former readiness-before-price ordering test is replaced by a no-pricing-call assertion. |
| 2026-12-03 | Implemented | Version JSON drops Go runtime metadata and adds `ux: gum`. | Reports the shell application rather than a removed backend; version output has independent shell coverage. |
| 2026-12-03 | Implemented | Move source pins and build markers into `config/sources.json`. | One authoritative data manifest; local Git fixtures cover annotated tags, SHAs, ambiguity, moved pins, hostile refs and missing contracts. |
| 2026-12-03 | Implemented | Consolidate local/Azure readiness checks; remove redundant ACR-help and quota-extension probes. | Uses VM regional/family usage directly. Legacy/current AKS and flat/nested PostgreSQL responses are supported; missing, ambiguous or malformed metadata stays UNKNOWN. Unresolved workload/model/bootstrap gates remain blockers. |
| 2026-12-03 | Implemented | Apply selected azd settings only after the allowlisted snapshot parses successfully; block live Azure checks on environment errors. | No evaluation, partial target, ID disclosure or raw stderr. Explicit empty options remain distinct from omitted options. Shell tests cover malformed snapshots, context matching, secret redaction and no pricing calls. |
| 2026-12-03 | Implemented | Supervise bounded native commands and clean their timeout process groups on cancellation. | Gum still animates actual work. Real-Gum Ctrl-C and headless SIGTERM tests verify child termination, private-file cleanup and no partial report. Bash 4.4+ is required for associative arrays and reliable empty-array handling under nounset. |
| 2026-12-03 | Implemented | Retire Go production/unit/RPC tests, module manifests and generated worker binary. | Behavioral coverage moves to Bats CLI, source, readiness, pricing and terminal tests. Private request/worker-build tests and exact-decimal string assertions are obsolete; public JSON, passthrough and failure/safety checks remain. |
| 2026-12-03 | Implemented; image acceptance pending | General-purpose pinned container base; Bats/ShellCheck setup instead of Go downloads/builds. | Existing Azure/Gum pins retained. Fresh-image, ARM64, hosted Codespaces and Git Bash acceptance remain separate gates; no container runtime is available in this workspace. |
| 2026-12-03 | Live smoke verified | Match the observed PostgreSQL compute product name, distinct from its storage product name. | The public API uses `PostgreSQL Flexible Server` for compute and `PostgreSQL Flex Server` for storage. A live-shape fixture covers the primary rate and duplicate-primary rejection. An actual default-region estimate with the former v5 node priced all eight supported items; the total correctly remained UNKNOWN. |
| 2026-12-03 | Implemented | Change the app NodePool, preflight and pricing lookup to `Standard_D8as_v4`. | v5 was reported restricted in Switzerland North. Focused fast and heavy checks cover v4 SKU/family selection and pricing; live availability and quota remain unverified. The public API returned the Switzerland North v4 on-demand Linux meter as non-primary, so its estimated node cost remains UNKNOWN. |

#### Local refactor acceptance

- At the shell-only refactor checkpoint, local setup passed composed ShellCheck
  analysis, Bash syntax checks, the then-current 48 Bats tests, and help/version
  smokes with Go excluded from PATH. The current post-create hook runs the fast
  suite instead; full acceptance remains an explicit separate gate.
- At that checkpoint, read-only `diagnose --output json` produced one valid
  report, no pricing, `ready: false`, and exit 1. The subsequent preflight
  redesign removed fixed application-workload failures; unimplemented workload
  gates remain documented separately and are not implied by a green preflight.
- Before the v4 switch, an actual public-API estimate priced all eight supported
  items, including default PostgreSQL compute. It remained approximate and
  partial, with an UNKNOWN total; no Azure authentication or resource mutation
  was performed.
- Thirty isolated Linux headless help invocations measured **6.5 ms median,
  8.4 ms p95**, versus the pre-refactor 6 ms / 9 ms baseline. No build,
  download, persistent cache or artificial delay runs on launch.
- `git diff --check` and stale worker/build-reference checks passed.
- **Still pending:** a fresh Dev Container build and complete rebuilt-image
  acceptance. This shared workspace has no Docker, Podman or Dev Container
  executable. Hosted Codespaces, ARM64 and Windows/Git Bash acceptance are
  also unverified. Shared host tooling and local azd state were preserved.

### Switching to Codespaces

1. Commit and push all intended changes to `main`. Codespaces reads the
   published repository, not uncommitted local files.
2. [Create a Codespace](https://codespaces.new/faxg/azEthel?quickstart=1)
   from `main`, or connect VS Code to it. Wait for the image build and editor
   extension installation to finish. An existing Codespace needs the latest
   commits and **Codespaces: Rebuild Container**.
3. The configuration declares `GitHub.copilot` and `GitHub.copilot-chat`
   alongside Bicep and Kubernetes extensions. This is the supported
   [VS Code extension configuration](https://code.visualstudio.com/docs/devcontainers/containers#_managing-extensions),
   not a Copilot binary or credential baked into the Docker image. Sign in
   with an entitled GitHub account if prompted; organization policies still
   apply. Extension installation and Copilot access must be confirmed in the
   hosted session.
4. Wait for automatic post-create setup after rebuilding, then run the
   [developer-environment acceptance gate](#developer-environment) from the
   repository root before Azure authentication or deployment. The image
   build installs tools; the post-create hook validates the Gum shell and
   runs shell-native regression tests; no application compilation is needed.
5. This local Copilot SDK conversation, machine-local tools, and customizations
   are not guaranteed to transfer. Start a fresh chat with the prompt below
   if necessary. Do not copy tokens or local credential directories.

```text
Read .azure/deployment-plan.md and .azure/ethel-alignment.md first.
Use README.md for navigation and setup details.
Summarize the verified checkpoint and unresolved deployment gates.
Run the local developer-environment acceptance gate without Azure sign-in.
Continue with the documented next development steps; do not guess missing
ETHEL inputs, change Azure contexts, provision resources, or apply Kubernetes
manifests without explicit operator approval.
```

For later read-only Azure checks, authenticate `az` and `azd` separately using
the approved flow, confirm subscription and tenant, and configure matching azd
targets as described in the [README](../README.md#infrastructure-provisioning).
The CLI defaults do not persist azd configuration. `./azethel diagnose`
does not switch contexts or make Azure changes; required UNKNOWN results
remain blockers. Raw passthrough commands do not enforce deployment gates.

### Next development steps

1. Rebuild the Dev Container, wait for automatic Bash/Gum test setup,
   then confirm the hosted Codespaces gate and Copilot availability. Record
   actual results; local tests alone do not accept a rebuilt container.
2. Resolve the [ETHEL inputs](ethel-alignment.md): version-compatible model
   catalog and derivation/document-processing configuration, separate
   migration/runtime database roles and secure key/bootstrap handoff,
   hostname/TLS and observed request timeouts, and measured per-process
   requests/limits. Keep unknowns explicit; do not synthesize workload
   manifests from guessed values.
3. Verify model/API availability, quota, private DNS and credential delivery;
   implement secure bootstrap and application workloads, then connect guarded
   image-build/deployment orchestration to the shared preflight and staged
   secret setup.
4. Only after the remaining static/live gates and explicit operator approval,
   attempt chargeable Azure provisioning and the application acceptance tests.

## Architecture risk: synchronous browser chat

> EthelApp's `/api/chat/send`
> waits for JSON from Flow. The BFF's default upstream send timeout is 780s;
> Flow allows 660s for a turn plus 45s for persistence, before admission margin.
> [Front Door caps origin response timeout at 240s](https://learn.microsoft.com/azure/frontdoor/how-to-configure-origin#origin-response-timeout)
> and is not the baseline. The AKS Gateway path still has proxy, load balancer,
> and client timeouts to verify. Smoke-test a normal chat and characterize a
> deliberately slow request over real public HTTPS. Record the observed limit
> and warn operators if it cuts off valid turns; a timed-out client request
> does not prove the turn failed. Do not redesign chat, add a second ingress
> stack, or mask the problem with retries. Durable resolution may require
> upstream asynchronous submission/polling or an application protocol change.

### Implementation evidence and remaining gates

- Microsoft documents [static NAP NodePools](https://learn.microsoft.com/azure/aks/node-auto-provisioning-node-pools)
  with `replicas` and an exact `karpenter.azure.com/sku-name` requirement.
  This is a candidate for the one D2as_v6 app node; verify support for the
  selected Automatic/Kubernetes version and isolate app scheduling without
  removing managed system/surge capacity. Node replacement may temporarily
  require extra capacity.
- [AKS Automatic custom networking](https://learn.microsoft.com/azure/aks/automatic/quick-automatic-custom-network)
  needs an API-server subnet (at least /28), system and user node subnets,
  and a cluster identity with Network Contributor on the VNet. Include the
  separate delegated PostgreSQL subnet; validate non-overlapping CIDRs.
  `infra/modules/network.bicep` contains these subnets and a linked private
  PostgreSQL DNS zone; it is referenced by `infra/main.bicep` through the
  infrastructure-only `azure.yaml` entry point. Its fixed
  `10.77.0.0/16` VNet must be checked against the selected AKS pod/service
  CIDRs and any future connected networks before deployment. Ensure AKS
  identity role assignment and the database DNS link precede their consumers.
- [Application routing Gateway](https://learn.microsoft.com/azure/aks/app-routing-gateway-api)
  is enabled by default on new Automatic clusters from Kubernetes 1.36.
  The [managed default domain](https://learn.microsoft.com/azure/aks/app-routing-default-domain)
  additionally requires the app-routing add-on, feature registration,
  aks-preview extension and a `DefaultDomainCertificate`. Automatic Gateway
  availability alone does **not** enable managed DNS/TLS. Validate the
  selected version and explicit preview opt-in before provisioning.
- The read-only CLI preflight checks the selected Azure CLI subscription,
  compares it with the selected azd environment's configured subscription and
  tenant targets without printing IDs or changing either context, and checks
  provider state, region allowlist, VM SKU and one-node vCPU usage, AKS GA
  version listing, and PostgreSQL SKU listing. It also checks local Bicep
  compilation and Kustomize rendering when the tools are present. `UNKNOWN` is
  not readiness. Missing azd targets, permissions, AKS Automatic regional
  support, provider quota, managed system/surge capacity,
  PostgreSQL version/pgvector
  compatibility, DNS/TLS setup, model configuration, and bootstrap are not
  verified. Neither quota nor SKU listing guarantees allocation.
- The pinned Flow contract requires installation-owned model and derivation
  configuration, separate migration/runtime roles and secure key handoff.
  Presence of build and process markers is not proof of compatibility,
  successful builds or an operational application.
- Managed Foundry account/project/model/private-network provisioning and the
  nonsecret model catalog are implemented. Model quota, allocation, exact
  pinned-Flow API/file compatibility and successful private AKS calls remain
  unverified. `existing`/`disabled` modes are not supported by provision.
- The pinned App and Flow source contracts require password-based PostgreSQL
  connection strings. The initial Entra-only PostgreSQL draft could not run
  these sources. The current module enables password and Entra authentication,
  keeps the bootstrap administrator Entra-backed, and accepts its password
  only as an azd Key Vault secret reference mapped to a Bicep secure parameter.
  `azethel provision` internally creates dependencies, generates or reuses the
  Key Vault secret, and then enables PostgreSQL; users do not toggle phases.
  This avoids plaintext in local environment values or deployment outputs.
  A bootstrap process for migration/runtime roles is still unbuilt.
- `k8s/base` currently contains only the namespace and a static NAP NodePool
  constrained to one on-demand `Standard_D2as_v6` user node. Its Cilium
  dataplane label lets NAP account for per-node Cilium overhead; its node limit
  permits temporary replacement capacity. The app/Flow Deployments, Services,
  NetworkPolicies, Gateway and HTTPRoute are intentionally withheld until
  required model/derivation inputs, role bootstrap, hostname/TLS and measured
  per-process resource settings are available. The overlay is not ready to
  apply and can incur node charges if applied.

---

## 1. Objective

Create `azEthel`, a small Azure Developer CLI (`azd`) and Bicep repository that:

- provisions a standalone demonstrator into one azd-managed resource group plus
  AKS's automatically managed node resource group;
- builds EthelApp and EthelFlow from selectable Git branches, tags, or commits;
- supports initial deployment and redeployment from independently selectable
  App and Flow refs, with no release-promotion or GitOps machinery;
- provisions shared ACR, Key Vault, Storage, PostgreSQL, monitoring, and optional
  Microsoft Foundry model deployments;
- deploys the application topology to Azure Kubernetes Service (AKS);
- performs database, secret, and application bootstrap without returning secrets
  to the local shell or storing them in `azd` environment files;
- removes the environment with `azd down`.

Canonical source repositories:

| Application | Source URL | Initial ref | Verified commit |
|---|---|---|---|
| EthelApp | `https://gitlab.com/ethz-ai-for-education/ethel/ethelapp` | `deploy-ethelapp-prod-20261122T204717Z` | `f9dd2ba7ba34bd91d0bdb48816a70a4c5b770aed` |
| EthelFlow | `https://gitlab.com/ethz-ai-for-education/ethel/ethelflow` | `deploy-ethelflow-prod-20261122T204637Z` | `ba14c73b38d3a4a7ced312b2894631cf7e8fd555` |

These public tags match the previously reviewed commits; the team's deployed
digest pair is unconfirmed. Verify default tags still resolve to these SHAs.
Resolve explicit refs to fetchable commits before building. Label images with
the resolved commits and deploy by immutable image digest.

### What "one command from an empty subscription" means

`azd up` can create and configure all deployable resources in an existing,
billed Azure subscription. It cannot create the subscription, grant the
operator permissions, manufacture unavailable regional capacity, approve a
quota request, accept preview risk on the user's behalf, or install `azd`
before `azd` itself is invoked. Those conditions are validated before
provisioning and failures include exact remediation.

---

## 2. Runtime Decision: AKS Instead of Container Apps

### 2.1 Evidence

EthelFlow is not a single web service. Its deployment contract consists of one
immutable image started as 13 processes:

- main API;
- embedding;
- vector search;
- chunk retrieval;
- template completion;
- reasoning;
- file-to-text;
- provider-files;
- derivation worker;
- store-text;
- chunk-text;
- store-chunks; and
- store-vectors.

The HTTP processes expose Kubernetes-style liveness and readiness endpoints.
The worker has a readiness command. File extraction can run for 600 seconds,
the caller waits up to 630 seconds, and the worker attempt budget is 720
seconds. EthelApp is a separate React/FastAPI BFF image.

Both repositories contain Kubernetes resources, but they are local-development
examples, not deployable production definitions. They use placeholder secrets,
local PostgreSQL, MinIO/S3, mutable tags, and incomplete security and resource
settings. They are inputs to the design only.

### 2.2 Decision record

Use **AKS Automatic**, with one dedicated `Standard_D2as_v6` application node
plus Automatic-managed system/surge capacity. It follows ETHEL's reported
topology and uses the upstream Kubernetes contracts without translation. The
configured node size is restricted in Switzerland North for the tested
subscription; verify node availability, quota, and workload sizing.
Use one replica per workload. This does not imply high availability or a
concurrency guarantee. Do not implement smaller Standard, staging, production,
or Container Apps profiles in the first release.

---

## 3. Application Contracts

### 3.1 EthelApp

- Build from `backend/Dockerfile`, not the repository-root SPA-only Dockerfile.
- Route port 8000 through the managed Gateway to a ClusterIP Service. Do not
  create a separate public Service for EthelApp.
- Run in deployed mode with secure cookies and a generated session secret of
  at least 32 characters.
- Require PostgreSQL, the private EthelFlow URL, and the generated EthelFlow API
  key.
- Default to EthelApp's existing internal authentication.
- Optionally configure the existing SWITCH edu-ID OIDC implementation.
- Do not advertise Microsoft Entra application login: it is not implemented by
  the application. Entra is used for Azure control-plane and workload identity.

### 3.2 EthelFlow

- Build one `linux/amd64` image from a clean Git archive.
- Build with `ETHELFLOW_INSTALL_AZURE_BLOB=1`.
- Set `ETHELFLOW_RUNTIME_MODE=deployed`.
- Run all 13 commands from the authoritative `DEPLOYMENT.md`.
- Use one image digest for every process in a release.
- Keep all EthelFlow Services private (`ClusterIP`).
- Preserve `/healthz`, `/readyz`, worker readiness, migration, bootstrap,
  dependency, and rollout-order contracts from the source documentation.
- Set explicit resource requests and limits after a measured baseline; do not
  copy local manifest omissions.

### 3.3 Shared data and model dependencies

- PostgreSQL Flexible Server with `pgvector`.
- Azure Blob Storage instead of local filesystem or MinIO.
- A compatible Azure OpenAI interface for embeddings and reasoning.
- Required embedding model: `text-embedding-3-large`, 3072 dimensions.
- A dynamically validated reasoning model and optional low-latency deployment.
- No model name, version, deployment SKU, or regional quota is assumed to be
  permanently available.

---

## 4. Target Architecture

### 4.1 Simplicity review

Use clean Bicep instead of ETHEL's Terraform and keep Kustomize, Workload
Identity, Key Vault CSI, migration Jobs, and Azure Monitor/Log Analytics.
Keep Automatic's required defaults; do not add a separate service mesh,
Grafana or GitOps just for the demonstrator. Explicitly select application and
AI regions; do not add a region-scoring engine.

### 4.2 Azure service architecture

```mermaid
flowchart TB
    User[Browser user]
    Operator[Operator<br/>azethel CLI + azd]

    subgraph RG[azd environment and AKS-managed node resources]
        ACR[Azure Container Registry]
        KV[Azure Key Vault]
        Blob[Storage account / Blob]
        PG[(PostgreSQL Flexible Server<br/>private access + pgvector)]
        Foundry[Azure OpenAI<br/>separate eligible EU region]
        Logs[Log Analytics<br/>Container Insights]

        subgraph VNet[Virtual network]
            subgraph AKS[AKS Automatic]
                GW[Managed Gateway / HTTPRoute]
                App[EthelApp BFF<br/>1 Deployment]
                Main[EthelFlow main API]

                subgraph Agents[Private EthelFlow Services]
                    HTTP[11 private agent Deployments]
                    Worker[1 derivation worker]
                end

                Jobs[Migration and bootstrap Jobs]
                CSI[Key Vault CSI + Workload Identity]
            end
        end
    end

    User -->|HTTPS| GW --> App
    App -->|ClusterIP| Main
    Main --> HTTP
    HTTP --> Worker
    HTTP --> PG
    HTTP --> Blob
    HTTP --> Foundry
    Worker --> PG
    Jobs --> PG
    Jobs --> KV
    CSI --> KV
    ACR --> AKS
    AKS --> Logs
    Operator -->|azd up / deploy / down| RG
```

Only EthelApp is publicly routed. EthelFlow-to-EthelFlow calls use Kubernetes
DNS and ClusterIP Services and never traverse the public Gateway.

### 4.3 Network and trust boundaries

```mermaid
flowchart LR
    Internet[Internet] -->|TLS| Gateway[AKS managed Gateway]
    subgraph VNet[Azure VNet]
        Gateway --> App[EthelApp]
        App -->|ClusterIP| Flow[EthelFlow Services]
        Flow -->|Private DNS / TLS| PG[(PostgreSQL)]
    end

    Flow -->|HTTPS + managed identity| Blob[Blob Storage]
    Flow -->|Private Link HTTPS + API key| AI[Foundry endpoint]
    Pods[Authorized pods] -->|CSI + workload identity| KV[Key Vault]

```

Storage and Key Vault use public service endpoints protected by identity and
the cluster's known egress path in the demonstrator. Foundry uses a private
endpoint and VNet-linked private DNS; PostgreSQL is private because it carries
the primary application data. Private endpoints for other PaaS services are
deferred to avoid multiplying DNS zones and failure modes.

### 4.4 Identity architecture

```mermaid
flowchart TB
    Operator[Operator Entra identity] --> ARM[Azure Resource Manager]
    Kubelet[AKS kubelet identity] -->|AcrPull| ACR[Container Registry]
    Runtime[Runtime workload identity] -->|Blob data| Blob[Storage]
    Runtime -->|Read secrets| KV[Key Vault]
    Bootstrap[Bootstrap workload identity] -->|Create/update secrets| KV
    Bootstrap -->|Short-lived Entra token| PG[(PostgreSQL)]
    KV -->|Mounted runtime values| Pods[EthelApp and EthelFlow pods]
```

No Azure client secret is stored in Kubernetes. Application credentials that
the existing code still requires are generated once and sourced from Key Vault.

### 4.5 AKS Day-0 configuration

These choices are difficult or disruptive to change later:

| Setting | Demonstrator choice | Rationale |
|---|---|---|
| Cluster type | AKS Automatic | Match ETHEL's demonstrator |
| API server | Public, managed Entra, Azure RBAC, local accounts disabled | Allows local `azd` orchestration; identity remains Entra-based |
| Pod networking | Azure CNI Overlay | Conserves VNet addresses and supports scale |
| Dataplane/policy | Cilium | NetworkPolicy and efficient dataplane |
| Egress | Standard load balancer with known outbound IP | Allows restrictive service firewalls |
| Node OS and disk | Supported Automatic defaults | Check the selected version and SKU; no retired node images |
| Initial pool | One dedicated app node plus Automatic system/surge capacity | Match reported topology; verify supported pool configuration and scheduling |
| Initial node | `Standard_D2as_v6` (2 vCPUs / 8 GiB) | Restricted in Switzerland North for the tested subscription; resolve access or select an available SKU, then verify allocation and workload headroom. |
| Pod identity | OIDC issuer + Workload Identity | No Azure client secrets in pods |
| Secrets | AKS Key Vault Secrets Provider add-on and CSI driver | Centralized secret source with rotation |
| Registry | ACR attached through kubelet identity | Digest-pinned private images |
| PostgreSQL | Delegated private subnet + private DNS | Database is not publicly reachable |
| Upgrades | Supported stable version, patch auto-upgrade, node OS security channel, maintenance window | Avoid pinning an obsolete patch version |

The cluster version is selected from the currently supported stable versions at
deployment time. The plan does not pin today's reported default forever.

### 4.6 Initial workload configuration

- One `ethel` namespace, one runtime service account, and one bootstrap service
  account.
- Default-deny ingress NetworkPolicy plus explicit EthelApp-to-main and
  EthelFlow dependency paths.
- Hardened pod security contexts: non-root, no privilege escalation,
  read-only root filesystem where the images permit it, dropped capabilities,
  and seccomp `RuntimeDefault`.
- Resource requests/limits and startup, readiness, and liveness probes.
- Container Insights and selected AKS control-plane logs with bounded Log
  Analytics retention.
- Public HTTPS smoke test with real chat, plus the slow-request characterization
  described in the architecture risk above.

### 4.7 Public endpoint

Use [AKS application routing Gateway API](https://learn.microsoft.com/azure/aks/app-routing-gateway-api)
and one `HTTPRoute` for EthelApp. For installs without a customer domain, use
the [managed `aksapp.io` domain and TLS](https://learn.microsoft.com/azure/aks/app-routing-default-domain).
The domain feature (not the whole Gateway add-on) is preview: require explicit
opt-in, eligible region, registered `DefaultDomainPreview`, and a verified
configuration path for the pinned AKS version. Check documented CLI/extension
versions if CLI is needed to enable the feature. Do not silently register
anything or fall back to HTTP. Managed DNS and certificates replace cert-manager
on this path. Without preview consent, use an operator-owned DNS name and
cert-manager, matching ETHEL's reported approach. In both paths, wait for the
route, DNS resolution and trusted TLS before reporting success.

---

## 5. Azure Resources

Provision the environment in one `azd` resource group; AKS owns its separate
node resource group:

| Resource | Purpose | Shared? |
|---|---|---|
| Virtual network and subnets | AKS nodes and private PostgreSQL | Yes |
| AKS Automatic cluster | EthelApp and all EthelFlow processes | Yes |
| Azure Container Registry | Application and bootstrap images | Yes |
| Key Vault | Runtime and generated secrets | Yes |
| Storage account and Blob containers | Ethel document/file storage | Yes |
| PostgreSQL Flexible Server | EthelApp/EthelFlow databases and pgvector | Yes |
| User-assigned managed identities | Bootstrap and workload access | By responsibility |
| Private DNS zone | PostgreSQL name resolution | Yes |
| Log Analytics workspace | Container and control-plane logs | Yes |
| Managed Foundry account and project | Embedding and inference deployments | Yes |
| Public IP/load balancer | Managed Gateway frontend | Yes |

Application Insights is not created initially because neither reviewed
application is currently shown to emit Application Insights telemetry. Creating
an unused APM resource would not improve observability. It can be added with
explicit OpenTelemetry instrumentation later.

### 5.1 Regional decision

The default residency scope is the Microsoft EU Data Boundary, not one Swiss
region. Application/data resources and Foundry deployments have separate
location parameters because the best AKS capacity region is not necessarily
the region with the best compatible model catalog and quota.

`AZURE_LOCATION` and `AZURE_AI_LOCATION` are selected once during
`azethel configure`. The CLI limits choices to the checked-in EU Data Boundary
allowlist and validates the chosen application region for AKS, PostgreSQL,
Storage, Key Vault, ACR, and Monitor. The AI region is checked against the same
allowlist, but model version, API support, quota and allocation are not queried
by the current provision path; Azure deployment validation and live acceptance
remain gates.

The CLI may show compatible alternatives, but it does not score or silently
select a region. The operator's choices are persisted in the `azd` environment
so later deploys cannot drift. This is intentionally simpler and more
predictable than a dynamic region-selection engine.

The checked-in allowlist includes its Microsoft documentation source and
last-reviewed date. Region membership alone is not treated as proof of
compliance: each selected service, deployment type, diagnostics setting, and
support-data exception must be checked against the current EU Data Boundary
commitments.

---

## 6. Identity and Secret Model

### 6.1 Operator identity

Normal `az login`/`azd auth login` is used. The simplest prerequisite is Owner
on the target subscription. A narrower combination is acceptable if it permits:

- resource-group and resource creation;
- role assignment creation;
- resource-provider registration;
- AKS managed Entra configuration;
- Cognitive Services model/quota discovery; and
- deletion of the created resource group.

The operator identity is not copied into application configuration.

### 6.2 Workload identities

Use two user-assigned managed identities and matching Kubernetes service
accounts:

- `ethel-runtime`: Blob data access and Key Vault secret read for application
  workloads. Only opted-in EthelFlow pod templates mount the Foundry
  SecretProviderClass, which is scoped to namespace `ethel`;
- `ethel-bootstrap`: PostgreSQL bootstrap and Key Vault secret write.

The account key is synchronized to the `ai-provider-api-key` Key Vault secret
after `azd provision`; the Bicep outputs and azd environment contain no key.
Keyless model access can replace API-key configuration only after application
support is verified. The runtime identity's existing Key Vault role is
vault-scoped, so Kubernetes authorization and workload opt-in must remain
restricted; this is not per-secret Azure RBAC isolation.

Role assignments are scoped to the individual resources, not the resource
group, except where an Azure service requires broader scope.

### 6.3 Secret generation

The planned bootstrap will generate:

- EthelApp session secret;
- EthelFlow API key;
- PostgreSQL application-role passwords; and
- other machine credentials required by the source contract.

The initial EthelApp human administrator credential is not generated. With the
default `ETHEL_AUTH_MODE=internal`, the pinned App's
[admin bootstrap script](https://gitlab.com/ethz-ai-for-education/ethel/ethelapp/-/blob/f9dd2ba7ba34bd91d0bdb48816a70a4c5b770aed/scripts/make_ethelapp_admin.py)
creates the fixed username `ethelapp_admin`; the operator chooses its password
and provides it through a secure Key Vault secret. This internal-password path
is for development and testing, not production authentication. The pinned App
enforces a minimum of eight characters during bootstrap; azEthel will not
duplicate that check or add a separate password policy. The bootstrap Job
mounts the secret as a file and sets `ETHELAPP_ADMIN_PASSWORD_FILE`; it must
never pass the password as an argument or print it. The operator keeps the
chosen password in their approved password manager. The script securely
prompts when run interactively, and reruns preserve the existing password
unless `--reset-password` is explicitly used.

When `ETHEL_AUTH_MODE=oidc`, there is no internal password to deliver. The
operator signs in with the configured identity provider and explicitly promotes
the intended existing OIDC account using the pinned script's `--oidc` workflow.
This is not automatic first-user promotion. The default v1 path remains
`internal`; OIDC requires its separate provider configuration and attended
promotion.

The PostgreSQL server enables both password and Microsoft Entra authentication.
This is required because the pinned App and Flow sources consume password DSNs;
they do not expose a documented Entra-token database-auth path. The
`ethel-bootstrap` managed identity remains the Entra administrator for
administrative bootstrap.

The server's initial administrator password is a secure Bicep parameter sourced
from an azd Key Vault secret reference. `azethel provision` creates Key Vault/AKS
first when necessary, generates the credential into a private temporary file,
stores it directly in Key Vault, and provisions PostgreSQL. Operators do not
toggle phases; reruns reuse references or existing canonical secrets. The
provisioning identity must already have vault secret metadata/read/write access;
the command fails explicitly rather than escalating privileges if access is
denied. The azd environment stores only a Key Vault reference. App and Flow
runtime/migration role passwords still require a Kubernetes bootstrap Job.

This follows Microsoft's current guidance for [azd environment secrets](https://learn.microsoft.com/azure/developer/azure-developer-cli/environment-secrets),
[Bicep Key Vault secure parameters](https://learn.microsoft.com/azure/azure-resource-manager/bicep/key-vault-parameter),
and the [PostgreSQL Flexible Server resource](https://learn.microsoft.com/azure/templates/microsoft.dbforpostgresql/2025-08-01/flexibleservers).

A small, pinned `azethel-bootstrap` image contains only the Azure identity/Key
Vault client, PostgreSQL client, and bootstrap code needed by Jobs. It prevents
secrets from passing through local process arguments, command output, Bicep
outputs, or `azd` environment files.

After managed Foundry deployment, `azethel provision` retrieves the account
selected by `AZURE_AI_ACTIVE_KEY` (`key1` by default) into a mode-700
temporary workspace, compares it with the existing `ai-provider-api-key`
secret, and writes it through a private file only when missing or changed.
The selector is nonsecret azd state; keys are never emitted as deployment
outputs or saved in azd settings.

Kubernetes Secrets are materialized only when an application cannot consume a
CSI-mounted file. They remain derived runtime state; Key Vault is the source of
truth.

---

## 7. Foundry Provisioning and Runtime

The [Foundry implementation plan](../docs/foundry-deployment-plan.md) records
the source-backed model contract, implemented Bicep/provision integration,
private AKS connectivity, Key Vault key synchronization, runtime renderer and
remaining acceptance gates. No live Azure deployment or model call has been
performed.

`AZURE_AI_MODE`:

| Mode | Behavior |
|---|---|
| `managed` | Implemented; provisions the configured account and deployments |
| `existing` | Not supported by `provision` |
| `disabled` | Not supported by `provision`; selected Flow sources require model calls |

Default managed deployments in `config/settings.json`:

- embedding: `text-embedding-3-large`, 3072 dimensions;
- inference: `gpt-5.4-mini`, version `2026-03-17`, `DataZoneStandard`;
- initial capacity: 10 units per deployment, subject to Azure's live capacity
  range, quota and availability;
- account key selection: `AZURE_AI_ACTIVE_KEY=key1` by default; `key2` is
  available for staged rotation;
- low latency: optional and disabled by default.

Current `diagnose` checks do not query model versions, deployment SKUs or
quota. Verify the configured versions, API/file behavior and capacity in the
selected AI region before provisioning; an ARM validate pass is not proof of
model compatibility or successful allocation. The inference SKU uses EU Data
Zone processing, not a single-region guarantee. No global deployment is
configured.

The selected Foundry region may differ from the application/data region.
Configured account region, model, version, SKU, capacity and aliases are saved
as nonsecret azd settings; API compatibility and quota results are not
currently recorded because they are not checked automatically.

If the selected reasoning workflow requires Responses/file-input behavior, the
compatibility smoke test must exercise that exact API path; a successful simple
chat-completions call is not an adequate proxy.

---

## 8. Parameters

### 8.1 Required or confirmed once

| Parameter | Recommended initial value | Notes |
|---|---|---|
| `AZURE_ENV_NAME` | chosen by operator | Drives globally unique names |
| `AZURE_LOCATION` | `swedencentral` | Must be in the maintained EU Data Boundary allowlist; existing azd settings can override the default |
| `AZURE_AI_LOCATION` | `swedencentral` | Independently configurable; existing azd settings override the default; verify model availability and quota |
| `ETHELAPP_SOURCE_URL` | canonical GitLab URL | Public source |
| `ETHELAPP_SOURCE_REF` | Pinned App tag in §1 | Branch, tag, or SHA |
| `ETHELFLOW_SOURCE_URL` | canonical GitLab URL | Public source |
| `ETHELFLOW_SOURCE_REF` | Pinned Flow tag in §1 | Branch, tag, or SHA |
| `AZURE_AI_MODE` | `managed` | `managed`, `existing`, or `disabled` |
| `ETHEL_AUTH_MODE` | existing internal auth | Optional SWITCH OIDC |
| `PROVISION_POSTGRES` | Internal switch managed by `azethel provision` | PostgreSQL defaults on; use `--skip-postgres` to omit it without deleting existing resources |
| `POSTGRES_ADMIN_PASSWORD` | azd Key Vault secret reference | Secure parameter only; no plaintext in azd env files or outputs |
| `ETHELAPP_ADMIN_PASSWORD` | operator-chosen secret in Key Vault | Mounted as a short-lived file for the EthelApp admin bootstrap; not a Bicep parameter or output |

### 8.2 Optional tuning

| Parameter | Default | Notes |
|---|---|---|
| Application node | `Standard_D2as_v6`, one node | Validate SKU and quota, including system/surge headroom |
| AKS Kubernetes version | `1.36` for read-only CLI checks | Validate regional support and configure azd separately |
| PostgreSQL SKU / tier | `Standard_D2s_v3` / `GeneralPurpose` for read-only CLI checks | Temporary demonstrator sizing; validate against ETHEL, region, pgvector and connection capacity |
| `POSTGRES_VERSION` | `16` for read-only CLI checks | Validate version and pgvector support before deployment |
| `LOG_RETENTION_DAYS` | `30` | Keep ingestion bounded |
| `ENABLE_LOW_LATENCY_MODEL` | `false` | Adds quota and usage |
| `AZURE_AI_DEPLOYMENT_SCOPE` | `eu-data-boundary` | Reject global processing SKUs |
| Public hostname | Managed AKS domain with explicit preview opt-in, otherwise operator-supplied | Validate before provisioning |

Existing-model mode additionally asks for endpoint and deployment names.
Secrets/API keys are prompted into Key Vault or acquired from an existing Key
Vault reference; they are not persisted by `azd`.

CLI fallback values are displayed with their source and are not written to azd
or substituted into its parameter file. Configure and validate the azd
environment separately; defaults do not prove availability or readiness.

### 8.3 Outputs

Safe outputs only:

- EthelApp HTTPS URL;
- resource group and resource names;
- AKS cluster name;
- ACR login server;
- resolved source commits and image digests;
- selected model deployment names and versions;
- operational commands;
- authentication mode and first-login URL; and
- `ethelapp_admin` as the initial internal login name when internal auth is enabled,
  plus instructions to retrieve the operator-chosen password from their
  password manager.

There is no default EthelApp admin password. The future installer must accept
the operator-chosen password through secure secret input and store it in Key
Vault; it is not generated for display. No password, API key, connection
string, or token is an output.

---

## 9. Prerequisite and Preflight Model

### 9.1 Local tools

| Tool | Requirement | Current observation |
|---|---|---|
| Bash 4.4+, Gum 2.0.2, jq 1.6+, GNU coreutils | Direct shell flow, rich terminal UX, bounded commands and JSON processing | Container installs Gum with verified amd64/arm64 checksums plus jq/coreutils |
| curl | Public retail pricing in estimate | Explicit bounded HTTPS requests; no pricing in diagnose |
| Go 1.26+, ShellCheck, Bats-core 1.5+, util-linux script | Build and test Bubble Tea UI, shell validation and terminal tests | Shared `bash tests/run.sh tests/terminal.bats` entry point for UI changes |
| Azure CLI | At least 2.86.0 for current local checks | Container pins and verified 2.94.0 |
| Azure Developer CLI | Pin against the tested project and eventual hooks | Container pins and verified 1.40.1; deployment hooks remain unbuilt |
| Bicep | Compile the checked-in infrastructure | Container pins and verified 0.49.2 through Azure CLI |
| Git | Required for ref resolution and clean archives | Included in the general-purpose base; fresh image version/acceptance still pending |
| `kubectl`, `kubelogin` | Compatible with selected AKS version and Entra exec auth | Container pins and verified 1.36.7 / 0.2.22; live cluster compatibility/access remain unverified |
| Docker | Host prerequisite for a local Dev Container; not installed inside it | Codespaces supplies its host runtime. Future remote image builds still require ACR Tasks eligibility; no silent local-build fallback |

Use `./azethel` from the checkout root. The shell CLI composes Gum commands
rather than implementing terminal components. A separate Bubble Tea full-screen
UI reuses those same shell commands for guided setup and interactive forms.
Command handlers call existing tools; jq filters validate responses and
assemble one report for Gum/plain/JSON output. Gum is not required for
redirected/JSON output. Shell edits apply immediately; rebuilding is required
after UI edits, and no build is needed for CLI-only changes.
Raw passthrough uses shell `exec`, without Gum involvement, preserving
streams, working directory, environment, arguments, signals and exit status.

### 9.2 Subscription checks

The following is a broader future application-deployment checklist, not the
contract of `diagnose`. The implemented, read-only infrastructure preflight
is defined in the redesign checkpoint above; it deliberately does not require
unfinished application functionality. No application deployment entry point
enforces the full list yet.

Before creating chargeable resources, the shared preflight must:

1. verifies Azure CLI and `azd` authentication and active subscription;
2. validates both selected regions against the checked-in EU Data Boundary
   allowlist;
3. verifies the operator's effective permissions for resources and role
   assignments;
4. checks/registers required resource providers only after presenting the
   planned changes;
5. confirms AKS, PostgreSQL, Storage, Key Vault, ACR, Monitor, and the selected
   Gateway HTTPS mode are supported in the application region;
6. validates the requested AKS VM SKU and lists alternatives if it is
   restricted;
7. uses `az quota` first for compute and network quota, while treating
   unsupported quota responses as unknown rather than unlimited;
8. checks known SKU, quota and allocation restrictions, including surge
   headroom; marks uncertain capacity as unknown and handles allocation
   errors without silent SKU/region changes;
9. validates PostgreSQL SKU/version and `pgvector` availability;
10. checks the AI region against the EU allowlist; model/API support, deployment
    scope and quota still require a live preflight and acceptance test;
11. rejects global model-processing SKUs in the default profile;
12. fetches both refs from their canonical GitLab repositories; rejects missing
   commits, ambiguous short names and incompatible source layout, and verifies
   required Docker targets, migration/bootstrap entry points and config inputs;
13. checks globally unique name availability; and
14. prints a redacted deployment and estimated-cost summary.

Provider set:

- `Microsoft.Authorization`
- `Microsoft.Compute`
- `Microsoft.ContainerRegistry`
- `Microsoft.ContainerService`
- `Microsoft.CognitiveServices`
- `Microsoft.DBforPostgreSQL`
- `Microsoft.Insights`
- `Microsoft.KeyVault`
- `Microsoft.ManagedIdentity`
- `Microsoft.Network`
- `Microsoft.OperationalInsights`
- `Microsoft.PolicyInsights`
- `Microsoft.Storage`

Report **pass / fail / unknown** with remediation. Missing tools, project
artifacts, invalid refs, known incompatibilities and unverifiable required
settings block application deployment. Distinguish quota/permission query failure
from a negative result. Live capacity cannot be guaranteed. `diagnose` performs
read-only Azure what-if but no registration or other resource writes; provider
registration requires explicit operator consent.

### 9.3 Expected fail-fast conditions

The future guarded workflow must stop before partial application deployment
when the following conditions hold. Today's raw `./azethel azd up` is not that
workflow and does not automatically run `diagnose`:

- required tools, IaC, workload files or configuration are missing;
- role assignments cannot be created;
- either selected region is outside the maintained scope;
- the requested node SKU/capacity is unavailable in the selected application
  region;
- no required Foundry model/API/SKU/quota combination satisfies the EU Data
  Boundary profile;
- PostgreSQL/pgvector is unsupported;
- a source ref cannot be resolved;
- the EthelFlow clean build contract is not met; or
- any secret would have to be printed or persisted locally.

---

## 10. `azd` Lifecycle

This is the target lifecycle. The current `azure.yaml` has infrastructure
only, no application services or deployment hooks; raw `azd` passthrough does
not implement this orchestration or automatically enforce these gates.

```mermaid
flowchart LR
    User[Operator] --> CLI[azethel CLI]
    CLI --> Diagnose[diagnose<br/>tools, auth, project, regions]
    Diagnose -->|valid| AZD[Azure Developer CLI]
    Diagnose -->|actionable failure| Stop[Stop before Azure changes]

    AZD --> Up[azd up]
    AZD --> AppDeploy[azd deploy ethelapp]
    AZD --> FlowDeploy[azd deploy ethelflow]
    AZD --> Down[azd down]

    Up --> Preflight[Preflight<br/>SKU, quota, models, refs]
    Preflight --> BicepCore[Bicep phase 1<br/>network, AKS, ACR, KV, monitor]
    BicepCore --> Secret[Internal Key Vault secret generation<br/>PostgreSQL administrator]
    Secret --> BicepDb[Bicep phase 2<br/>private PostgreSQL]
    BicepDb --> Build[ACR Tasks build<br/>clean source archives]
    Build --> Digest[Resolve immutable digests]
    Digest --> Kustomize[Render and apply<br/>Kustomize overlay]
    Kustomize --> DB[PostgreSQL/bootstrap Jobs]
    DB --> Migrate[Application migration Jobs]
    Migrate --> Flow[Ordered EthelFlow rollout]
    Flow --> App[EthelApp rollout]
    App --> Verify[HTTPS, auth, API, storage,<br/>database, model, timeout smoke tests]

    FlowDeploy --> Build
    AppDeploy --> Build
    Down[azd down] --> Delete[Delete resource group]
```

The `azethel` command is intentionally a validation and usability layer, not a
second deployment engine. It delegates state and lifecycle operations to
`azd`, Azure operations to Azure CLI, and Kubernetes operations to `kubectl`.

The CLI collects readiness results separately from presenting them, so a future
deployment entry point can reuse the same checks and fail-closed policy. A
future Deploy to Azure button should be an adapter over the same infrastructure
and deployment workflow, not a second implementation. An ARM portal template
alone does not perform the staged secret bootstrap, source builds, migrations,
and Kustomize rollout; those still require orchestration and operator inputs.
No button or full application deployment orchestrator is implemented yet.
The infrastructure-only `azethel provision` command handles dependency/secret
ordering, applies configurable defaults, confirms billable creation, and
explicitly does not claim successful application deployment.

### 10.1 `azethel up`

1. `preprovision`: run non-secret preflight and resolve source commits.
2. Delegate infrastructure creation to `azethel provision`, which creates the
   network, AKS, shared services, and Key Vault as needed.
3. Internally generate/store or reuse the PostgreSQL administrator credential,
   then provision PostgreSQL (enabled by default; optional skip). There is no
   manual phase flag or password prompt.
4. Bootstrap the namespace, database roles, and application secrets
   idempotently; keep application rollout out of `postprovision`.
5. Build from the clean resolved commits using ACR Tasks, resolve digests, run
   version-matched migrations, and roll out Flow in dependency order before
   App. Apply the Gateway/route and execute public HTTPS and authenticated
   journey checks.

The command succeeds only after the public URL and internal dependency checks
pass.

### 10.2 Independent deployment

`./azethel update ethelflow [--ref <branch|tag|sha>]`:

- resolves only the EthelFlow ref;
- builds one clean image;
- runs compatible migrations;
- updates all 13 workloads to the same digest in dependency order;
- waits for readiness and performs flow-specific smoke tests; and
- leaves EthelApp untouched unless an explicit compatibility gate fails.

`./azethel update ethelapp [--ref <branch|tag|sha>]`:

- resolves only the EthelApp ref;
- builds the BFF image;
- runs EthelApp migrations;
- updates only EthelApp;
- waits for readiness and tests the public endpoint.

`./azethel up` takes independent `--app-ref` and `--flow-ref` options. Ref
overrides are resolved and validated before the deployment, and recorded as
deployed only after the relevant rollout succeeds. `configure` selects an
explicit environment without resetting existing refs/settings; all mutating
commands verify tenant, subscription, environment and target before acting.
Prove one `azd` service hook path first; do not duplicate build or rollout logic.

```bash
./azethel up --app-ref refs/tags/deploy-ethelapp-prod-20261122T204717Z --flow-ref refs/tags/deploy-ethelflow-prod-20261122T204637Z
./azethel update ethelflow --ref sd/demonstrator
./azethel update ethelapp --ref f9dd2ba7ba34bd91d0bdb48816a70a4c5b770aed
```

Deployments record URL, requested ref, resolved commit, build ID, image digest,
and rollout timestamp in non-secret release metadata.

### 10.3 Removal

`./azethel deprovision` deletes the selected resource group through Azure CLI,
not Bicep incremental deployment or an unscoped `azd down`. It shows the exact
target, requires typed confirmation (or explicit `--yes`), waits for deletion
and verifies absence before clearing cached deployment outputs/secret references.
Environment, targets and sizing settings persist. The entire group is removed,
including unrelated resources/data; use a dedicated group. Azure manages removal
of AKS-owned resources. Review external resources/backups, recoverable data,
retained names and residual charges. No automatic purge. `--purge` handles only
soft-deleted Key Vaults matching the original group and azEthel environment tags;
it cannot override the purge protection enabled by the template. Stop/start is
not a first-release requirement.

---

## 11. Workload Packaging

Use Kustomize, not Helm, for the first implementation:

- `k8s/base`: namespace, service accounts, Services, Deployments, Jobs,
  ConfigMaps, NetworkPolicies, and security defaults;
- `k8s/overlays/azure-demo`: Azure identities, CSI, ingress, resource sizing,
  and Azure service settings;
- generated, ignored overlay fragments: image digests and environment-specific
  names only.

The repository does not copy the existing local manifests wholesale. It
extracts only verified commands, ports, probes, and dependency names.

Supply version-compatible model catalog, derivation registry, and document
processing settings as installation-owned configuration. Validate them before
provisioning. Keep per-service rollouts separate from shared configuration;
do not introduce a runtime adapter or a release controller.

Implemented so far: the base defines the `ethel` namespace and one static NAP
NodePool constrained to an on-demand `Standard_D2as_v6` node. It is not a
workload rollout. Do not apply it until remaining configuration, hostname/TLS,
database bootstrap and measured per-process resource requirements are resolved.

---

## 12. Repository State and Planned Additions

Current relevant layout:

```text
azEthel/
├── .azure/
│   ├── deployment-plan.md
│   └── ethel-alignment.md
├── .devcontainer/
│   ├── Dockerfile
│   ├── devcontainer.json
│   └── setup.sh
├── .dockerignore
├── .gitattributes
├── azethel
├── cmd/azethel-ui/ (Bubble Tea TUI and focused Go tests)
├── go.mod, go.sum
├── azure.yaml
├── README.md
├── scripts/
│   ├── cli.sh, ui.sh, runtime.sh, settings.sh, report.sh
│   ├── commands/ (diagnose, refs, estimate)
│   ├── filters/ (checks and prices)
│   ├── completion.sh
│   └── report.jq
├── config/
│   ├── eu-data-boundary-regions.txt
│   └── sources.json
├── infra/
│   ├── main.bicep
│   ├── main.parameters.json
│   └── modules/
│       ├── aks.bicep
│       ├── identities.bicep
│       ├── network.bicep
│       ├── foundry.bicep
├── postgres.bicep
│       └── shared.bicep
├── k8s/
│   ├── base/
│   └── overlays/
│       └── azure-demo/
└── tests/ (Bats CLI/domain/real-terminal regression tests)
```

Still planned: ETHEL-owned derivation configuration, bootstrap image/package
and Jobs, application workloads and deployment hooks. Foundry model/API
compatibility and private in-cluster access remain unverified.
Shared ACR, Key Vault, monitoring, and Storage are currently grouped in
`shared.bicep`, not separate modules.

Keep one command runner with bounded timeouts, cancellation, actionable
errors, and secret redaction. Avoid retrying uncertain mutations. Keep prompts
out of automation; use explicit flags and meaningful nonzero exit codes.

---

## 13. Cost Model

Show an estimate before provisioning: Automatic management charges, the D2
node and system/surge compute, disks, Gateway load balancer and public IP,
PostgreSQL and backups, ACR, Storage, logs and model usage in the separately
selected AI region. Separate fixed and usage-based costs; clearly label
unknowns instead of presenting a false total. Bound log retention and use
explicit teardown for disposable environments.

Implementation status: only the standalone `estimate` command looks up prices.
It prices the Linux app node at 730 hours/month
and currently matchable AKS Automatic charges, ACR Basic, 50 GB Hot LRS Blob
data, 5 GB Log Analytics ingestion, 128 GB PostgreSQL storage, and compute for
the selected PostgreSQL SKU/tier. Only unambiguous prices contribute to a
partial subtotal. Networking, Gateway/load balancer/public IP, extra/surge
nodes, excess backup, Key Vault operations, ACR usage beyond Basic allowances,
and AI provisioning/usage remain excluded; the total is UNKNOWN. This is not
the required full-footprint estimate. Extend the shared estimator before
using it in future deployment and `--dry-run` paths; never substitute
unverified prices or present the subtotal as a complete bill.

---

## 14. Validation and Acceptance

### Developer environment

After rebuilding the Codespace or local Dev Container, wait for automatic
[post-create setup](../.devcontainer/setup.sh) to finish. No manual setup or
activation is needed. The following optional acceptance checks run from the
repository root, without signing in to Azure or provisioning anything:

```bash
bash tests/run.sh --all
gum --version
jq --version
./azethel --help
./azethel az version --output json
./azethel azd version
./azethel az bicep build --file infra/main.bicep --stdout >/dev/null
kubectl kustomize k8s/overlays/azure-demo >/dev/null
kubectl version --client --output json
kubelogin --version
```

All commands must exit zero; Azure CLI output must be valid JSON. The current
image build and full gate remain pending. Wait for automatic setup, run the
gate in the rebuilt container, and confirm Copilot is installed and usable.
A successful gate establishes developer-tooling readiness only, not Azure RBAC,
capacity, source image build success, or application deployment readiness.
ARM64 and hosted Codespaces results remain unverified until actually run.

### Infrastructure

- Bicep lint and what-if succeed.
- All application/data and Foundry resources are in their persisted eligible EU
  Data Boundary regions.
- Model deployments use an accepted EU data-zone or regional processing scope,
  never an implicit global processing SKU.
- AKS local accounts are disabled and Entra access works.
- PostgreSQL has no public endpoint.
- ACR pull works through managed identity.
- Workload Identity and Key Vault CSI work without client secrets.
- No deployment output or `azd` environment contains a secret.

### Workloads

- Every Deployment reaches Available.
- Every process uses the expected EthelFlow image digest.
- Probes pass and failed dependencies prevent readiness.
- NetworkPolicies block unintended ingress.
- Database migrations are idempotent.
- `vector` extension and expected dimensions are verified.
- Blob read/write works through workload identity.
- Model compatibility tests cover embeddings and the actual reasoning API.
- Exercise the internal file-to-text/worker path against the selected refs'
  documented budgets.
- Validate public DNS, trusted TLS, login and ordinary chat. Document where a
  deliberately slow synchronous request times out, as described above; do not
  claim streaming or long-turn parity without evidence.

### Lifecycle

- A clean `./azethel up` creates a usable environment after preflight.
- `azd deploy ethelapp` changes only EthelApp resources.
- `azd deploy ethelflow` updates all flow processes to one digest and preserves
  rollout order.
- Ref changes resolve and record immutable commits.
- Failed rollout retains enough release metadata for explicit rollback.
- `azd down` removes the resource group and documents soft-delete behavior.

---

## 15. Implementation Phases

### Phase 1 - Architecture review (approved)

- [x] Record ETHEL baseline, intentional deviations, and open questions.
- [x] Flag synchronous chat timeouts and managed-domain preview constraints.
- [x] Approve the revised plan before implementing.

### Phase 2 - Implement the first vertical slice

- [x] Confirm the intended repository: `faxg/azEthel`, branch `main`.
- [x] Implement the direct Bash/Gum CLI, source checks, read-only defaults,
  partial Azure context/SKU checks, and partial retail cost estimator.
- [x] Configure the pinned general-purpose Dev Container, tool Features, and declared
  Copilot editor extensions; configure automatic Bash/Gum validation with no
  startup Azure authentication or provisioning.
- [x] Connect infrastructure-only `azure.yaml`, clean Bicep, and staged
  PostgreSQL administrator-secret parameters.
- [ ] Confirm an Azure target, access, regional compatibility, quotas and
  consent; complete the remaining preflight gates.
- [x] Add managed Foundry account/project/model/private-network resources,
  selected-environment settings and secure Key Vault account-key sync.
- [x] Add a nonsecret runtime ConfigMap/ServiceAccount/CSI template and an
  environment-scoped renderer.
- [ ] Resolve ETHEL-owned inputs, verify Foundry model/API compatibility,
  wire Kustomize application workloads and secure bootstrap Jobs.
- [ ] Implement and prove one guarded service deployment path, Gateway/HTTPS,
  image builds, and independent App/Flow deployment.

### Phase 3 - Static validation

- [x] Replace Go testing/build setup with Bats behavioral/PTY tests and composed
  ShellCheck analysis. Local checks do not accept the container image.
- [ ] Build the Dev Container image, wait for automatic Bash/Gum validation,
  and pass the complete developer-environment gate.
- [ ] Re-run the developer-environment gate in hosted Codespaces and confirm
  Copilot installation/sign-in. ARM64 has not been tested.
- [ ] Complete Windows/Git Bash launcher acceptance, Kubernetes schema/policy
  validation, secret scanning, and the remaining infrastructure checks.
- [ ] Run Bicep what-if against the confirmed subscription with required access.

### Phase 4 - Deploy and prove

Not started. Requires the remaining gates and explicit operator approval.

- Run preflight and show the cost/resource summary.
- Run `azd up`.
- Execute infrastructure, identity, database, storage, model, workload,
  timeout, and public HTTPS tests.
- Exercise both independent deployment paths.
- Exercise `azd down`.

Architecture approval permits local implementation; it is not authorization
to provision Azure resources. Azure mutations remain gated by the unresolved
inputs, access/capacity checks, cost review, and explicit operator approval.

