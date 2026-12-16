# Workload deployment on the provisioned foundation

**Reviewed:** 2026-12-15, infrastructure code checkpoint `7c75f49`.
**Status:** The CLI stages are implemented and covered by local rendering and
workflow checks. On 2026-12-16, the AKS managed `aksapp.io` domain was enabled
and its HTTPS CRDs verified. The read-only workload preflight passes; App
administrator credential creation is deferred to the first rollout. The first
billed rollout, dependency/model checks from pods and browser acceptance remain
unverified.
**Scope:** Deploy the pinned EthelApp/EthelFlow demonstrator onto the existing
infrastructure. Preserve data, identities, credentials and the selected azd
environment. Infrastructure deltas require their own preview and confirmation.

This is the next-step plan. The [architecture](../.azure/deployment-plan.md),
[ETHEL alignment log](../.azure/ethel-alignment.md) and
[Foundry contract](foundry-deployment-plan.md) remain supporting references.
Historical checkpoints in those documents are not current deployment evidence.

## 1. Current state: implementation versus evidence

Read-only inspection used the saved `ethel-smoke` environment and its current
group, `rg-ethel-42bf35c5`, in Sweden Central. These names identify this review,
not defaults to hardcode into deployment scripts.

| Area | Observed state | What this does not prove |
|---|---|---|
| Provisioning | Latest top-level deployment and all six module deployments succeeded; `./azethel validate --deployed` passed | Application health, complete drift detection or successful teardown/recreation |
| AKS | Running, Kubernetes 1.36; four Ready nodes observed; OIDC, Workload Identity, CSI and Container Insights enabled | Application capacity or a steady-state node/cost baseline |
| Application scheduling | No `ethel` namespace or `ethel-application` NodePool; ARM node-pool listing was empty despite live nodes | Absence of node charges; Automatic capacity must also be inspected through Kubernetes |
| PostgreSQL | Version 16, `Standard_D2s_v3`, Ready; private access, password and Entra auth enabled | Application databases, grants, migrations or SQL connectivity from pods |
| Vector prerequisite | `azure.extensions` is `uuid-ossp,vector`; no restart is pending | Extension installation/version and the actual migration still need verification |
| Foundry | Both configured models succeeded: `text-embedding-3-large` v1 / Standard and `gpt-5.4-mini` 2026-03-17 / DataZoneStandard, capacity 10 each | Compatibility with the pinned Flow adapters or successful inference |
| AI networking | Private endpoint approved; account public access disabled | Private DNS and HTTPS from an actual workload |
| Credentials | Enabled `postgres-admin-password` and `ai-provider-api-key` secret metadata exists; no App admin credential is saved yet; values were not read | Initial rollout creates a unique App admin secret and reference; CSI synchronization and database login remain unverified |
| Images | ACR repository listing is empty | No application image build or immutable release has been established here |
| Public routing | Managed Gateway API and application routing are enabled with NGINX disabled; `approuting-istio` is accepted; the managed domain is `6b226c44f871020001a00ef9.swedencentral.aksapp.io`; required HTTPS CRDs are established | An application Gateway/route, certificate issuance for the App host, public DNS/TLS readiness or public endpoint |
| Kubernetes packaging | Local overlay renders only Namespace, shared ConfigMap and static NodePool; separate Foundry renderer exists | Application Deployments, Services, Jobs, policies or a synchronized Secret |

The review used a disposable kubeconfig, removed afterward; the user's default
Kubernetes context was not changed. No resources, role assignments, secrets or
workloads were changed. No model requests or SQL queries were performed.

### Architecture assessment

Keep the existing design:

- Bash owns operations; Gum presents CLI output and the Bubble Tea UI delegates
  to the same shell workflow. Do not duplicate deployment logic in Go.
- azd/Bicep owns infrastructure; Kustomize owns workload packaging. Use native
  Azure/Kubernetes tools and the existing bounded command runner.
- Only EthelApp is public. Flow main, its agents and PostgreSQL stay private.
  Blob uses Workload Identity; current Flow model adapters still need API keys.
- Keep separate runtime/bootstrap identities and migration/runtime database
  roles. Key Vault remains authoritative; CSI/Kubernetes Secrets are delivery.
- Keep the demonstrator scope: no Helm conversion, GitOps controller, service
  mesh, Front Door, production-HA claim or application-protocol rewrite.

The main gap is the missing workload delivery path, not missing Azure services.
Two infrastructure prerequisites are also missing: the database extension
allowlist and managed Gateway API installation. Do not rebuild AKS/PostgreSQL.

The live group retains three Foundry private DNS zones while current Bicep
declares only the OpenAI zone. Incremental deployment can retain older resources;
inventory their consumers before any separate cleanup. Do not delete them as
part of deploying the application. Similarly, do not remove managed/system
nodes based on a point-in-time count.

## 2. First-release boundary and decisions

**Target:** one App Deployment and all 13 Flow Deployments, initially one
replica each; real database-backed chat, document derivation/retrieval and
PDF/image attachment journeys through trusted HTTPS.

Use the [pinned source pair](../config/sources.json), installation-owned
configuration and existing internal App authentication. The fixed login is
`ethelapp_admin`; its password is generated uniquely on first rollout unless
overridden from a private file, and never logged.
Keep OIDC, independent updates, azd service hooks, TUI integration and combined
`up` out of this release. Do not build a second renderer or release controller.

Before the corresponding implementation/execution gate, settle:

| Decision | Recommended starting point | Required evidence/consent |
|---|---|---|
| Source/configuration | Retain current pins; adapt the public catalog and derivation registry, tenant `ethz`, space `ada3_large` | Validate the exact pinned schemas, service URLs, processing profiles and App/Flow compatibility; do not wait indefinitely for private overlays |
| Model contract | Test the already-deployed aliases and current API settings first | Real pinned-adapter embeddings/chat/Responses/Files checks; no silent model substitution or reduced attachment support |
| HTTPS | Managed `aksapp.io` only for this test release | Explicit preview consent and verified prerequisites. If unavailable or declined, stop before workload deployment; choose a customer-domain approach separately, never fall back to HTTP |
| Capacity | Measure before finalizing requests/limits; keep current PostgreSQL sizing initially | Approve a provisional compute budget and test workload; the two-vCPU app-node default is not an application capacity claim |
| Delivery interface | One native Bash command: `./azethel deploy` | Uses current saved azd environment and existing native tooling. Keep [azure.yaml](../azure.yaml) infrastructure-only |

Missing inputs must fail explicitly with an actionable message, not render
placeholder values or silently change the installation's behavior.

### Operator contract

| Invocation | Contract |
|---|---|
| `./azethel deploy --help` | Explain scope, readiness checks, preview prerequisite, billable actions and recovery |
| `./azethel deploy --reset-admin-password` | Confirm a targeted App login reset; stage the new secret, run the pinned reset Job, then update the durable Key Vault secret. Retain the release lock and staged credential if reconciliation fails |
| `./azethel deploy --check` | Read-only application preflight: resolve pins; compare the saved target with live AKS, PostgreSQL, ACR, Storage and Foundry resources; check PostgreSQL extensions, configured model deployments, enabled Key Vault secret metadata, AKS read access/capabilities and the managed public domain. It does not prove ACR build/push authorization or workload identity access. No ACR build, Kubernetes write, model call, role assignment or secret creation |
| `./azethel deploy` | Run the same preflight, show one target/cost/scope confirmation, then build or reuse images, apply and verify the release on that cluster. Print the trusted App URL and the pending browser checks; do not claim those checks ran automatically |

Use the existing explicit `--yes` convention for approved noninteractive
execution; no interactive bypass by default. `--yes` is not preview enrollment
or authority to mutate infrastructure. Resolve the saved subscription, tenant,
resource group, AKS cluster, ACR and service outputs once. Check them against
live IDs and authenticate using a private disposable kubeconfig with Entra,
never `--admin` or the user's ambient context. Pass that target through each
stage; don't re-resolve it mid-run. Default output is one line per stage plus
errors/URL; diagnostics behind `--verbose` remain redacted.

Preflight reports missing prerequisites together with one-time setup guidance.
Prepare the separately approved PostgreSQL and Gateway changes **before**
`deploy`; it must never call `provision`, change roles, register features or
rotate credentials. It can create only the release's scoped ACR artifacts,
Kubernetes objects, database objects and workload secrets as documented.
Don't invoke `diagnose` as a blanket gate: infrastructure provisioning checks
are not a test of whether this already-provisioned target can run a workload.

## 3. Implementation sequence

### 1. Wire the CLI preflight, images and installation contract

**Touchpoints:** [source resolver](../scripts/commands/refs.sh),
[source pins](../config/sources.json), [shared settings](../config/settings.json),
[CLI](../scripts/cli.sh), one deployment command handler and the existing
workload renderer.

- Reuse ref resolution; fetch exact reviewed commits and build clean Git
  exports, never the dirty workspace. Both reviewed commits carry AGPLv3
  licenses. Keep notices and make corresponding source for the deployed
  revisions available as required before public access or image distribution;
  verify the license again for any ref override.
- Use ACR Tasks so Codespaces needs no Docker socket. Build App from
  `backend/Dockerfile` with the repository-root context and its `VCS_REF`
  contract. Build Flow's `runtime` target for `linux/amd64`, with
  `SOURCE_REVISION` and `ETHELFLOW_INSTALL_AZURE_BLOB=1`.
- Use the App and Flow release images for their own migrations and admin/key
  tools. The pinned Flow runtime with its Blob extras already includes
  `azure-identity` and `psycopg`, so the setup Jobs use that image instead of
  building a third utility image. Do not fork either upstream Dockerfile.
- Resolve published digests and revision labels. One Flow digest must serve all
  13 processes, its migrations and source-owned bootstrap tools.
- Keep static resources in Kustomize and extend the existing nonsecret render
  path for environment bindings; layer digest substitutions with Kustomize's
  `images` support. Keep the existing Foundry renderer invocation compatible.
  Use the pinned Flow DNS names and ports; set canonical agent base URLs
  explicitly where needed, never both a legacy endpoint and its canonical
  replacement. Use config refs for common settings and per-process patches for
  differences; avoid a generic YAML generator or duplicate inventory in Bash.
- ACR tags are discovery aids only. Reuse an existing digest only when its
  source revision, target architecture and build profile match. Verify both
  build and kubelet pull access; don't enable registry admin credentials.
- Save requested refs, commits, build IDs and digests as build evidence, not as
  a successful deployed release.

**Exit:** exact-image builds succeed; digests/revision labels match; complete
configuration renders without secrets or unresolved placeholders. Test builds
are billable and require confirmation. Upstream Docker-based local-smoke claims
must not be inferred from ACR build success.

### 2. Close substrate gaps and prove access from pods

**Touchpoints:** [PostgreSQL Bicep](../infra/modules/postgres.bicep),
[AKS Bicep](../infra/modules/aks.bicep),
[runtime renderer](../scripts/render-foundry-runtime.sh) and
[CSI/catalog template](../k8s/templates/foundry-runtime.yaml.in).

The prerequisite changes can be developed alongside step 1; image-based smoke
execution depends on its published artifacts.

- Review a targeted PostgreSQL parameter update to add **both `vector` and
  `uuid-ossp`**, required by the [pinned first Flow migration](https://gitlab.com/ethz-ai-for-education/ethel/ethelflow/-/blob/ba14c73b38d3a4a7ced312b2894631cf7e8fd555/alembic/versions/be78615815ca_initial_schema.py).
  Preserve existing allowlisted entries; verify effective values before SQL
  bootstrap. Preflight checks both. Do not add a generic parameter reconciler.
- Explicitly configure the supported **managed** Gateway API installation.
  ARM's routing implementation flag alone is insufficient in the observed
  cluster. Require Gateway API CRDs and an accepted `approuting-istio`
  GatewayClass; do not install arbitrary upstream CRDs or a second controller.
  Prepare this and the managed-domain add-on as an explicit one-time operation
  against the existing AKS cluster. Document the exact Azure CLI/extension
  checks, `DefaultDomainPreview` registration and provider refresh, managed
  Gateway API installation, app-routing enablement with NGINX disabled, and
  assigned domain discovery. Read back the live capabilities; use only the
  missing updates and verify a later infrastructure reconcile preserves them.
- Prepare the namespace, matching runtime/bootstrap ServiceAccounts and scoped
  CSI resources. Runtime federation subjects must match the existing Bicep.
- Under the approved deploy, create one tainted static app node and use it for
  the checks and workloads. Treat the configured two-vCPU SKU as an unproven
  starting point: require a chosen, available SKU and cost approval, inspect
  allocatable CPU/memory, and check aggregate requests including a Job or a
  replacement pod. If it doesn't fit, explicitly approve a larger node or a
  no-surge rollout (brief downtime); never fall back to shared/system nodes.
- Run bounded, synthetic dependency checks with the intended identities and
  published images. Prove private PostgreSQL TLS connectivity, Blob
  create/read/delete, CSI delivery and private AI DNS/HTTPS. Reuse bootstrap
  and migration checks where evidence is equivalent; don't create one Job per
  dependency.
- Test Flow's actual adapters: finite 3072-element embeddings; configured token
  boundaries; normal/streamed chat; schema output; PDF/image file upload,
  content-aware Responses and deletion. Reuse the detailed
  [Foundry acceptance contract](foundry-deployment-plan.md#approved-azure-execution-gates).
- Keep failures visible and credentials out of output. Do not open the private
  AI endpoint to make an external-shell check pass. Clean up synthetic objects.

**Exit:** dependency and model evidence from pods, not merely ARM success.
Render-only preflight never applies the NodePool. Node allocation and model
calls are part of the confirmed billable test.

### 3. Bootstrap databases, migrations and application credentials

**Touchpoints:** new bootstrap code/Jobs, version-matched App/Flow migration Jobs,
Key Vault-backed secret delivery and [administrator contract](../README.md#initial-ethelapp-administrator).

- Connect administratively through the bootstrap managed identity using a
  short-lived Entra token. Derive database/schema ownership and grants from
  both pinned migrations; create separate migration and restricted runtime
  credentials, not shared administrator DSNs.
- Create separate App and Flow databases on the existing server; install
  `vector` and `uuid-ossp` in Flow before its migration runs as the owner role.
  Azure rejects even `CREATE EXTENSION IF NOT EXISTS vector` from that
  unprivileged role. The default Flow build patches both affected revisions
  to verify the extensions without issuing extension DDL. Keep the migration
  and runtime roles out of `azure_pg_admin`.
  Grant and verify `USAGE` and `CREATE` on `public` for migration roles;
  database ownership alone does not guarantee those privileges.
  Verify installed versions and the actual `halfvec(3072)` HNSW index.
- Acquire one target-scoped lock before mutable work (for example, atomic
  creation of a named namespace ConfigMap with run ID; refuse contention,
  release only the owned lock, and require a documented check for active Jobs
  before clearing a stale lock). Run Job stages sequentially, wait for
  completion, and verify migration heads. Never release a lock while a
  mutating Job could still be active. A failed Job is evidence to inspect,
  not something to automatically retry. Use `backoffLimit: 0` for
  credential-writing Jobs and bounded deadlines.
- App: `python -m alembic -c /app/backend/alembic.ini upgrade head` (pinned
  head `0011_oidc_auth`); use `ETHELAPP_DATABASE_URL_FILE` and a mounted file.
  Flow: `python -m alembic -c /app/alembic.ini upgrade head` with
  `ETHELFLOW_POSTGRES_DSN` and the same catalog as runtime. Verify fresh DB
  and repeat at head; validate database hostname/TLS and correctly escaped DSNs.
- Handle Flow's documented checkpoint startup-DDL exception explicitly: one
  first-start main replica, documented schema privilege, and tested restart
  behavior. Do not promise DDL-free runtime grants unsupported by this source.
- Generate/reuse session, access-token and database-role secrets in Key Vault.
  Create the Flow App-client key after migrations with profile `ethelapp`,
  tenant `ethz` and surfaces `auth,admin,chatapi,assetapi,bundleapi`.
  Use the source tool's exclusive mode-0600 output-file interface, not stdout.
- Define recovery when key creation succeeds but vault publication fails.
  Inspect both sides, preserve working credentials, and stop for explicit
  orphan recovery rather than mint duplicate keys on every retry.
- To keep the one-time key inside the cluster, use the exact Flow image for the
  key command and the bootstrap utility for publication under the bootstrap
  identity, sharing only a restricted memory-backed volume in the same Job.
  Verify whether the pinned Flow image can use a small publisher entrypoint
  with installed dependencies; otherwise use a separate publisher container
  with bounded coordination. Do not use `kubectl exec`, local transport or
  logs to shuttle the value. Run stages must distinguish absent, already
  consistent and mismatched state. Never overwrite an unknown existing secret
  to make a retry pass.
- Run App admin bootstrap using `ETHELAPP_ADMIN_PASSWORD_FILE`. Reruns must
  preserve passwords and existing keys; resets/rotation are separate actions.
  Runtime pods must not receive migration or administrator DSNs.

**Exit:** migrations and bootstrap are repeatable without changing credentials
or losing data; runtime roles perform required operations but cannot perform
unrelated administrative actions. Secret handoff survives restart and failures
never print secrets or report success.

### 4. Roll out the complete internal application

**Touchpoints:** [Kustomize base](../k8s/base),
[Azure overlay](../k8s/overlays/azure-demo), configuration renderer and ordered
rollout helpers. Follow the pinned
[Flow deployment contract](https://gitlab.com/ethz-ai-for-education/ethel/ethelflow/-/blob/ba14c73b38d3a4a7ced312b2894631cf7e8fd555/DEPLOYMENT.md).

Required process set:

| Deployment(s) | Command | Port/probe |
|---|---|---|
| Flow main | `python -m ethelflow` | 8080; `/healthz`, `/readyz` |
| Eleven agents | `python -m ethelflow.agents.<module>` for `embedding`, `search_vectors`, `retrieve_chunks`, `complete_template`, `reasoning`, `file_to_text`, `provider_files`, `store_text`, `chunk_text`, `store_chunks`, `store_vectors` | 8000 each; `/healthz`, `/readyz` |
| Derivation worker | `python -m ethelflow.derivation_worker` | No Service; exec `python -m ethelflow.derivation_worker --check-ready` |
| EthelApp | Pinned backend image's default Uvicorn entrypoint | 8000; `/healthz` is process-only, `/readyz` checks DB connectivity |

- Set `ETHELFLOW_RUNTIME_MODE=deployed` everywhere. Deliver the catalog,
  derivation registry, `ETHELFLOW_STORAGE_BACKEND=azure_blob` and canonical
  Blob settings from the pinned contract. App gets
  `ETHELAPP_DEPLOYMENT_MODE=deployed`, `ETHELAPP_AUTH_MODE=internal`,
  `ETHELAPP_DEFAULT_TENANT=ethz`, `ETHELAPP_COOKIE_SECURE=true`, stable
  `ETHELAPP_SESSION_SECRET` (at least 32 characters) and
  `CHATAPI_BASE_URL=http://ethelflow:8080` / `CHATAPI_API_KEY`.
- Opt model consumers into CSI and `secretKeyRef` explicitly: main, embedding,
  reasoning and provider-files need the provider key. App does not.
  Vector consumers/migrations also need compatible catalog metadata.
- Add private ClusterIP Services, default-deny ingress and explicit
  App-to-main/Flow dependency paths. Test policies with real requests; do not
  guess dependencies from the architecture diagram.
- Add startup/readiness/liveness probes, bounded Job/rollout deadlines and
  supported hardened security contexts. Preserve writable temporary paths
  needed by OCR. Provider calls never belong in readiness probes.
- Use explicit requests/limits and the app-node selector plus matching
  toleration. Do not assume the node's nominal capacity is allocatable.
  Measure individual exact-image startup/OCR, then the combined deployment
  against the approved provisional budget; revise sizing with evidence.
- Install schema first, then roll out the 11 HTTP agents as one wave; verify
  store-text's claim guards before starting the worker and confirm
  reasoning/provider-files before starting main. Roll App after main and
  API-key bootstrap are ready. Verify every serving Flow replica uses the same
  digest. Keep a direct rollout if same-digest manifests are already current.
- Budget database connections across all processes, workers and migration
  Jobs, with server/operational headroom. Record peak memory, restarts,
  throttling and worker backlog under an agreed synthetic workload.

**Exit:** all 14 Deployments ready; worker diagnostic passes; private
authenticated App-to-Flow and persistent document/chat journeys succeed.
Missing configuration fails startup, and legacy `/flow` routes are absent.
The node SKU is accepted only after measurements, not by default-setting fiat.

### 5. Expose App through trusted HTTPS and hand off the browser test

- Implement the chosen hostname/TLS path. Managed default domain requires
  separate add-on enablement, preview registration/consent and a
  `DefaultDomainCertificate`; Automatic's Gateway implementation does not
  provide these by itself. Use no managed NGINX controller on this path.
- Use one `DefaultDomainCertificate`, one `Gateway` (`approuting-istio`),
  and one `HTTPRoute` for the App Service at `ethel.<assigned-domain>`. Keep
  certificate, route and Gateway in `ethel`. Authorize the actual managed
  proxy's namespace/labels in the App ingress policy. Permit public TCP 443
  to the managed Gateway pods despite namespace default-deny, without opening
  other Gateway ports. Wait for Gateway `Programmed` and route `Accepted` /
  `ResolvedRefs`, the certificate, public DNS and TLS hostname verification.
  Check from outside the cluster with no custom DNS, port-forward, or
  insecure TLS flags. Publish no public Flow Services or HTTP-only fallback.
  The route's `Link` response header points to corresponding source archives
  for the two reviewed releases.
- Test internal admin sign-in and secure sessions, workspace/tenant setup,
  ordinary chat, text-document upload -> derivation -> vector retrieval ->
  grounded answer, PDF/image attachments and a real scanned-PDF OCR case.
  Separate extraction quality evidence from model-understanding evidence.
- Characterize upload constraints, normal request latency and a deliberately
  slow synchronous chat over public HTTPS. The source's 780-second App timeout
  is not proof the Gateway/client supports it. Record the observed cutoff and
  user-visible behavior; do not mask uncertain outcomes with automatic retries.
- Verify persisted data after pod restart, denied unauthorized access, and
  absence of credentials from logs/browser configuration. Remove synthetic
  test content and provider files.

**Exit:** the command prints a browser-reachable URL only after automated
rollout, dependency and public TLS checks. Manual acceptance remains pending
until the operator exercises the browser checklist below. A green endpoint or
simple model call alone is not acceptance.

### 6. Finish the workload-only lifecycle and safe retries

Develop shared automation with each step rather than leave a manual-only
deployment at the end:

- Reuse existing runner, confirmation and change records. Keep one phase log
  and one nonsecret release result (refs, commits, digests, schema heads, URL
  and timestamp). No additional status, update or rollback command for v1.
  Preserve previous success on a failed retry; record the failed stage
  separately. Distinguish CLI verification from operator browser acceptance.
- Reapply the same release; interrupt a Job/rollout; test failed migration,
  missing secrets and invalid model settings. Retry only safe/reconciled
  operations, with no silent defaults or false success.
- Test application/config rollback only when schema compatibility permits.
  Never automatically downgrade schemas, drop data or deprovision on failure.
  Drain worker claims and respect source-specific rollback ordering.

**Exit:** a repeatable workload-only install/retry path with useful status and
operator recovery instructions. Independent App/Flow updates, full `up`,
automated rotation and production hardening follow this vertical slice.

## 4. Implementation finish line and manual CLI test

These are different milestones. **Manual deploy test ready** means the CLI
implementation, tests and runbook are ready for a separately approved live
run; it does not mean that the cluster has already served the application.
Do not stop implementation at render-only success or a partial Flow rollout.

**Implementation handoff checklist**

- [x] One documented CLI path with `--check`, confirmation and nonzero
  failures; no unsupported azd commands in the walkthrough.
- [x] Verified source/build contract, rendered inventory, secret boundaries,
  and mocked successful and failed stage ordering.
- [x] One-time operator steps documented with real, checked CLI syntax:
  save/select the target, add the two server extensions, enable the approved
  routing features and review sizing. First rollout creates the unique admin
  password in Key Vault; `--check` does not write or print credentials.
- [x] The README links to the command sequence, lock recovery and browser
  checklist. Live rollout, database reapplication and browser checks remain
  pending.

**One-time prerequisite runbook inputs:** resolve every target from the saved
environment and check it before any update. These are command shapes for
implementation, not a script to paste or permission to run changes now.

| Prerequisite | Setup and readback |
|---|---|
| PostgreSQL | Read `az postgres flexible-server parameter show --name azure.extensions` for the targeted server. Review the merged, case-normalized list; after separate approval apply it with `az postgres flexible-server parameter set --name azure.extensions --value <merged-list>`. Read back both extensions and any pending-restart state |
| Managed Gateway | Use the documented `az aks update --enable-gateway-api --enable-app-routing-istio` for missing capabilities. Discover the managed CRDs and accepted class with `kubectl`; do not infer them from an ARM property |
| Managed domain | Check feature registration and extension support first. Only with separate approval follow the [existing-cluster procedure](https://learn.microsoft.com/azure/aks/app-routing-default-domain#enable-on-an-existing-cluster), including `--nginx None` when enabling the add-on. Verify `az aks approuting defaultdomain show` and discover the certificate CRD before rendering the route |
| Admin password | No mandatory manual step: first rollout generates a unique password in Key Vault and saves its reference in azd; `deploy --check` is read-only. `--admin-password-file` allows an initial override without command-line exposure; use `--reset-admin-password` for subsequent changes |

**Operator walkthrough (first live acceptance run):**

1. Select the saved azd environment, confirm its group, complete the one-time
   prerequisites, and run `./azethel deploy --check`. Resolve failures before
   continuing; a pass does not prove a provider API or database login.
2. Run `./azethel deploy` interactively, review the target/cost/actions and
   confirm. Wait for both migrations, 14 ready Deployments, dependency checks
   and the public HTTPS URL. If it stops, diagnose the reported stage before
   retrying; do not rerun `provision` or delete anything to clear the error.
3. Open the emitted URL in a normal browser without an Azure login, tunnel or
   private DNS. Verify a trusted certificate and that protected functionality
   requires App login. Retrieve the unique password from the selected Key Vault
   and sign in as `ethelapp_admin`. Set/select the `ethz` workspace in the App,
   then run ordinary chat,
   document ingestion and retrieval with a known synthetic marker, a PDF/image
   reasoning case and a scanned-PDF OCR case. Refresh and verify persisted
   results, then sign out. Record the observed slow-request behavior separately.
4. Repeat the same approved deployment once and confirm the same URL, healthy
   services, retained data and no unintended new credentials. Record the
   browser outcomes and remaining limits. This is the live acceptance milestone.

On failure or interruption the CLI retains the `azethel-release-lock`
ConfigMap in `ethel`. Check its owner, inspect the named Jobs and pods, and
check ACR Tasks for a build that may have continued after the local timeout.
Do not delete the lock while a rollout or Job is active. Only after verifying
that all writes have stopped, and resolving any Flow database/Key Vault key
mismatch, may an operator remove that exact lock on the approved cluster and
retry. Existing credentials and application data are not reset by retry.

## 5. Validation and stopping rules

Use [the repository workflow](../AGENTS.md); do not introduce a new test runner.

- Source/build helpers: focused cases in `tests/refs.bats`, including pin
  mismatch, clean context, failed build and digest capture.
- Runtime rendering: `bash tests/run.sh tests/foundry-runtime.bats`; add focused
  cases for complete manifests, identity/secret references, process coverage,
  scheduling and invalid/missing configuration.
- Deployment orchestration: add focused Bats cases for a no-mutation check,
  target mismatch/consent, bounded failed stage and same-release retry.
  Run `bash tests/run.sh` if changing shared CLI behavior. Use scoped heavy
  tests only when changed behavior requires them.
- For any declarative infrastructure changes, add the corresponding focused
  provisioning checks. Do not implement TUI changes in this slice.
- Live acceptance is a separate, approved billable gate against this existing
  environment. Local mocks and static rendering cannot replace it.

The earlier infrastructure review ran read-only deployed-resource checks and
local Kustomize rendering. This planning pass checked pinned source contracts;
it did not run builds, alter Azure, or run the manual deployment test.
Teardown/recreation remains outside workload acceptance.

## References for the missing routing prerequisites

- [Managed application routing Gateway API](https://learn.microsoft.com/azure/aks/app-routing-gateway-api)
  requires the managed Gateway API installation as well as the implementation.
- [Managed default domain](https://learn.microsoft.com/azure/aks/app-routing-default-domain)
  documents the separate add-on, feature registration, certificate and
  no-domain HTTPS workflow. Recheck supported API/CLI versions before changes.
