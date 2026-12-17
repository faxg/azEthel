# Workload deployment runbook

`azethel deploy` installs the pinned EthelApp and all 13 EthelFlow processes in
`ethel` on an existing azEthel foundation. A first rollout reached trusted HTTPS
readiness on 2026-12-16. Check the current target independently; that result did
not establish repeatability, browser acceptance, or steady-state capacity.

See the [CLI walkthrough](../README.md#cli-walkthrough) for infrastructure and
the [architecture](architecture.md) for runtime boundaries.

For a new environment without local tools, [Portal deployment](portal-deployment.md)
orchestrates both foundation provisioning and this same workload release. It
also prepares the extension allowlist and managed HTTPS prerequisites after
explicit preview/cost consent. The CLI operations below remain separate;
`deploy` itself still does not repair infrastructure.

## Choose the operation

```mermaid
flowchart TD
    Start{"Goal"} -->|First release or repeat rollout| Preflight["Review target and prerequisites<br/>deploy --check"]
    Start -->|Change infrastructure| Infra["Review and reconcile with provision<br/>then validate --deployed"]
    Start -->|Reset App admin password| Reset["deploy --reset-admin-password<br/>confirm separately"]
    Start -->|Recover failed release| Recovery["Inspect active work and release lock"]
    Preflight -->|Pass and confirm| Rollout["deploy<br/>build, migrate and release"]
    Rollout -->|Success| Acceptance["Manual browser acceptance"]
    Rollout -->|Failure / interruption| Recovery
    Reset -->|Failure / interruption| Recovery
    Recovery -->|Safe to retry| Retry["Recheck and retry the original operation"]
```

`provision` does not release workloads; `deploy` does not repair Azure
infrastructure prerequisites. Both can leave partial changes after failure or
cancellation. Review costs and target before confirming either operation.

## Prerequisites

Select the intended azd environment in this checkout. `deploy --check` reads
the saved target, verifies App and Flow refs, Azure resource state, enabled
secret metadata, and AKS capabilities. It uses a private temporary Entra
kubeconfig, not the ambient context or AKS local admin credentials. It does not
write to Azure or Kubernetes, call models, or prove ACR build/pull and pod
dependency access.

Resolve each target from the selected environment before making any change.
Check or enable the following separately from the workload rollout:

| Prerequisite | Setup and readback |
|---|---|
| Private PostgreSQL | Read `az postgres flexible-server parameter show --name azure.extensions` for the targeted server. After approval, set `azure.extensions` to the **merged** list including `uuid-ossp` and `vector`; read it back and check pending restart. Preserve other extensions. |
| Managed Gateway API | Check the Gateway and HTTPRoute CRDs and an Accepted `approuting-istio` GatewayClass. For missing capabilities, see [AKS application routing](https://learn.microsoft.com/azure/aks/app-routing-gateway-api) and `az aks update --enable-gateway-api --enable-app-routing-istio`. |
| Managed `aksapp.io` DNS and TLS | Obtain explicit preview consent. Follow the [existing-cluster procedure](https://learn.microsoft.com/azure/aks/app-routing-default-domain#enable-on-an-existing-cluster), verify CLI/extension support, and use `--nginx None` when enabling the add-on. Verify `az aks approuting defaultdomain show` and an Established `DefaultDomainCertificate` CRD. Stop if unavailable; the CLI has no customer-domain or HTTP fallback. |
| Foundry | Require both deployments, private networking, and enabled Key Vault key metadata. See [Foundry integration](foundry-deployment-plan.md). |
| Image licensing | Before public access or image distribution, verify the licenses of the exact [source pins](../config/sources.json). The reviewed pins use AGPLv3; retain notices and make corresponding source available as required, including the applied Flow patch. |

If the domain check fails, run the read-only `az aks approuting defaultdomain
show` command printed by preflight to see the Azure CLI error; a failed query
does not establish that the domain is disabled. Check permissions, connectivity,
and CLI support first. The current Microsoft instructions require Azure CLI
2.86.0 or later and the `aks-preview` extension 19.0.0b26 or later. Once
explicitly approved, follow the linked procedure to register the preview
feature and enable it on the selected subscription and cluster; these are
separate changes, not part of `deploy --check`.

The initial App password needs no manual setup. See
[administrator setup](#initial-ethelapp-administrator) for an
initial override or a reset. Review the provisional app-node size and costs
before approving rollout; a larger node or a green preflight does not certify
throughput or availability.

## Rollout

Run the [read-only and billable commands](../README.md#cli-walkthrough)
separately. The interactive confirmation includes the selected target, ACR
builds, the application node, model checks, database/Key Vault writes, and
public exposure.

1. The CLI acquires a namespace release lock and ensures the App admin
   credential. ACR Tasks build App and Flow from clean Git exports, not the
   current worktree. Releases use both verified image digests. Source overrides are
   checked with `deploy --check` only; rollout uses the reviewed pins. The
   [Flow patch](../scripts/patches/ethelflow-azure-extensions.patch) makes the
   pinned migration verify bootstrap-installed extensions instead of attempting
   admin DDL.
2. The CLI applies the static Kustomize settings and private bindings.
   Setup Jobs prepare roles and databases, run both migrations, and configure
   the App-to-Flow key and App login. Reruns reuse existing credentials; they
   do not reset application data.
3. The dependency Job exercises PostgreSQL TLS, Blob create/read/delete
   under Workload Identity, and private Foundry embeddings and Responses.
   The CLI then waits for agents, the derivation worker, Flow main, and App
   before exposing App through managed DNS and HTTPS.
4. The CLI requires a Programmed Gateway, Accepted/ResolvedRefs route, and
   HTTP 200 on `/readyz` with trusted TLS. It records the URL and image
   evidence in the `azethel-release` ConfigMap, then releases its lock.

### Updating the release

An ordinary repeat `deploy` rebuilds and rolls out the reviewed pins, runs
setup and migrations again, and reuses existing credentials. It is not a
zero-downtime or automatic rollback mechanism. Before adopting new upstream
versions, review the ref and expected commit in
[sources.json](../config/sources.json), the required files and markers, the
[Flow patch](../scripts/patches/ethelflow-azure-extensions.patch), migration
compatibility, licenses and rollback/data-recovery plans. The patch is applied
only to its specific pinned Flow commit; a different commit also requires
reviewing the [build logic](../scripts/deploy-images.sh) and any equivalent
adaptation. `deploy --check --app-ref <ref>` or `--flow-ref <ref>` inspects an
alternate source contract but does **not** make that ref the next rollout's
source. Update the reviewed pins before a separately approved release. Source
checks are not a build or an application compatibility test.

After confirming a release, repeat the [acceptance checklist](#acceptance)
and verify preserved data and credentials. Model changes and key rotation
have their own [staged procedure](foundry-deployment-plan.md#rotation-and-model-changes).

## Initial EthelApp administrator

Sign in as `ethelapp_admin`. The first rollout generates a password in Key
Vault (`ethelapp-admin-password`); azd stores only a reference. Retrieve it
through an authorized Key Vault secret view. `deploy --check` does not create
or print credentials, and repeat deployments do not rotate them.

For an initial override, use `--admin-password-file /absolute/path`: a regular,
non-symlink file with mode `0600` or stricter, containing 8–256 bytes.
To reset without rebuilding, run `./azethel deploy --reset-admin-password`;
the file option is also supported. Reset requires Key Vault secret set/delete
access and may leave existing sessions valid. See [reset recovery](#recovery).
The CLI does not configure OIDC.

## Recovery

```mermaid
flowchart TD
    Failure["Release or reset failed / interrupted"] --> Target["Verify environment, cluster and failing stage"]
    Target --> Active{"Jobs, Job-owned pods or ACR Task still writing?"}
    Active -->|Yes / unknown| Wait["Inspect and wait until all writes stop"]
    Wait --> Active
    Active -->|No| State["Inspect lock owner and version<br/>reconcile database and Key Vault state"]
    State --> Stale{"Lock verified stale?"}
    Stale -->|No / unknown| Investigate["Do not remove lock; investigate"]
    Stale -->|Yes| Remove["Remove only that lock with UID and resource-version preconditions"]
    Remove --> Retry["Fix cause, recheck and confirm retry of original operation on same target"]
```

- Fix the reported stage on the **same target**. Do not rerun `provision`,
  rotate credentials, or delete the namespace to work around a workload
  failure. Inspect logs without sharing secret values or native tokens.
- After interruption or failure, `azethel-release-lock` can remain in `ethel`.
  Verify the cluster, exact lock owner, Jobs and Job-owned pods, and whether an
  ACR Task is still running. Reconcile any database/Key Vault mismatch. Remove
  only the verified stale lock, with UID and resource-version preconditions,
  after all writes have stopped.
- Password reset stages the new password in Key Vault before running the
  pinned App reset Job. It updates the durable secret only after that Job
  succeeds. If the database changed but Key Vault did not, the staged secret
  retains the new password; reconcile both before clearing the lock. A cleanup
  failure can also retain the lock after a successful reset.
- For an infrastructure failure, inspect Azure deployment operations and
  Activity Log before deleting the group. A reported AKS API-server delegation
  mismatch should be corrected in Bicep and reconciled, not worked around by
  deleting the subnet.

## Acceptance

Local test fixtures and `/readyz` do not replace browser tests. In a normal
browser, verify trusted HTTPS without an Azure login, tunnel, or private DNS.
Require App authentication, then sign in as `ethelapp_admin` and use `ethz`:

- Send ordinary chat; refresh and verify persisted results.
- Upload and index [known demo documents](#try-document-retrieval);
  verify answers referring to one and multiple documents.
- Exercise PDF and image attachments and a scanned-PDF OCR case. Verify
  requests through App/Flow, not just the provider APIs.
- Characterize a deliberately slow chat over public HTTPS. Record the observed
  timeout and whether the turn persisted; do not retry an uncertain request
  automatically. Sign out and check that protected actions require login.

### Try document retrieval

Upload the fictional [Northstar Learning Lab files](../demo/documents/) in the
`ethz` workspace. Create a bundle, add each uploaded asset to it, and wait for
indexing (**Ensure indexing** if needed). Select the bundle in a new chat:

| Ask | Expected information |
|---|---|
| When and where is the open house? | 14 October 2027, Cedar Hall, Lakeside Learning Centre |
| What happens after the break? | Inclusive course design at 15:20 |
| How many chairs are set out, and when do doors open? | 40 chairs; 13:15 |
| What is the projector fallback, and who leads operations? | Printed large-format charts; Anton Vale |

The files are not pre-ingested. Indexing and model calls incur usage charges;
remove the assets and bundle when finished.

On a separately approved repeat rollout, verify the same URL, healthy
workloads, preserved data, and no unintended credential changes. Record the
versions, capacity and observed limits separately from the repo defaults.
Infrastructure teardown/recreation is a separate destructive test.
