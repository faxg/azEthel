# Architecture and lifecycle

azEthel is a standalone, isolated **dev/test demonstrator**, not a production
or high-availability deployment. It uses AKS Automatic because the pinned
EthelApp and EthelFlow releases have Kubernetes-oriented build, migration,
service-discovery and worker contracts.

The diagrams describe the intended deployment and CLI behavior, not a live
inventory. A first deployment reached trusted HTTPS readiness on 2026-12-16;
that did not establish browser acceptance, repeatability, capacity or
teardown/recreation. See the [runbook](workload-runbook.md) for acceptance.

## Deployed target architecture

The foundation and the application release are separate. A foundation created
with `--skip-postgres` has no new PostgreSQL server and cannot support the
workload rollout. The managed `aksapp.io` route also has separately approved
preview prerequisites.

```mermaid
flowchart LR
    Browser["Browser"]
    Operator["Operator<br/>azethel / azd"]

    subgraph RG["Selected Azure resource group"]
        direction TB
        Registry["Azure Container Registry<br/>ACR Tasks and images"]
        Vault["Key Vault<br/>credentials and provider key"]
        Storage["Storage account<br/>documents container"]
        Logs["Log Analytics<br/>Container Insights"]

        subgraph VNet["Application VNet"]
            direction TB
            subgraph AKS["AKS Automatic / ethel namespace"]
                Gateway["Managed Gateway<br/>aksapp.io DNS and TLS"]
                App["EthelApp<br/>1 deployment"]
                Flow["EthelFlow<br/>main + 11 agents + worker"]
                Jobs["Release Jobs<br/>bootstrap, migrations, checks"]
                Gateway -->|HTTPS route| App
                App -->|Internal API / ClusterIP| Flow
            end
            PG[("PostgreSQL Flexible Server<br/>delegated subnet + private DNS<br/>optional foundation")]
            PE["Foundry private endpoint<br/>user subnet + private DNS"]
        end

        AI["Foundry AIServices account<br/>project + two model deployments<br/>independent AI region"]
        PE -->|Private Link| AI
    end

    Browser -->|Public HTTPS| Gateway
    Operator -->|Confirmed infrastructure changes| RG
    Operator -->|Confirmed release| Jobs
    Registry -->|Kubelet pulls verified digests| AKS
    Vault -->|CSI mounts / Secret references| App & Flow & Jobs
    App & Flow & Jobs -->|TLS| PG
    Flow -->|Workload Identity| Storage
    Flow & Jobs -->|OpenAI endpoint / API key| PE
    AKS -->|Container Insights| Logs
```

Only App has a public route. Flow uses Kubernetes DNS and ClusterIP Services;
ingress policies default to deny and allow required internal and Gateway
traffic. There is no HTTP or customer-domain fallback in the CLI. The normal
Foundry OpenAI hostname resolves through linked private DNS to the endpoint;
use the hostname, not an IP or project URL.

### Network and data boundaries

| Boundary | Implementation and consequence |
|---|---|
| Browser to App | Managed Gateway, managed DNS and TLS. Gateway readiness plus a trusted `/readyz` response is not a browser acceptance test. |
| AKS network | Azure CNI Overlay with Cilium; separate API-server, system and user subnets. The API subnet delegation must be retained. Check VNet, pod and service CIDRs for overlap before connecting networks. |
| PostgreSQL | Private delegated subnet and linked private DNS. Entra is used for bootstrap; the pinned applications use password DSNs over TLS. Bootstrap prepares separate migration owners and runtime roles and installs `vector` and `uuid-ossp`. |
| Foundry | Public access disabled; private endpoint in the AKS user subnet and linked OpenAI private DNS. The AI region is independent of the application region; Private Link does not imply single-region processing. |
| ACR, Blob and Key Vault | Public Azure service endpoints with authenticated access, not Private Link. Registry anonymous pulls and Blob anonymous/shared-key access are disabled. |
| Observability | AKS Container Insights sends data to Log Analytics. Managed CLI operation logs under `.azure/changes/` are local and are not an Azure audit log. |

The VNet uses `10.77.0.0/16`, with API `10.77.0.0/28`, system
`10.77.0.64/26`, user `10.77.1.0/24`, and PostgreSQL `10.77.2.0/27`.
The AKS pod CIDR is `10.244.0.0/16`; the service CIDR is `10.0.0.0/16`.
See [network.bicep](../infra/modules/network.bicep) and
[aks.bicep](../infra/modules/aks.bicep) for the source of truth.

### Identity and secrets

```mermaid
flowchart LR
    Deployer["Verified deployer<br/>Entra identity"] -->|Azure management and default AKS admin| AKS["AKS cluster"]
    Cluster["Cluster managed identity"] -->|Network Contributor| VNet["VNet"]
    Kubelet["Kubelet managed identity"] -->|AcrPull| ACR["ACR"]
    SA["ethel-runtime ServiceAccount"] -->|AKS OIDC federation| Runtime["Runtime managed identity"]
    BootstrapSA["ethel-bootstrap ServiceAccount"] -->|AKS OIDC federation| Bootstrap["Bootstrap managed identity"]
    Runtime -->|Blob Data Contributor| Blob["Storage account"]
    Runtime -->|Secrets User| Vault["Key Vault"]
    Bootstrap -->|Secrets Officer| Vault
    Bootstrap -->|Entra bootstrap| PG[("PostgreSQL")]
    Vault -->|CSI / Kubernetes Secret| Flow["Flow pods"]
    Flow -->|API key + private endpoint| AI["Foundry models"]
```

Azure client secrets are not needed in pods, but Flow still needs a Foundry
account key. Vault permissions are vault-scoped, not per-secret isolation;
restrict Kubernetes Secret reads and pod create/exec permissions. The deployer
receives the Foundry OpenAI User role and, by default, AKS Cluster Admin.
`AKS_CLUSTER_ADMIN_PRINCIPAL_ID` can designate another Entra **object ID**;
a saved override takes precedence over a shell value. The deployer still needs
role-assignment permission, and changing the recipient does not revoke earlier
grants. Key Vault access repair is limited to the deployer and selected vault:
`--fix-key-vault-access=false` disables it; legacy access-policy repair requires
explicit `--fix-key-vault-access`.

The PostgreSQL administrator password, App administrator password and Foundry
key are stored in Key Vault; azd holds references where needed, not plaintext
secret values. See [Foundry credentials and rotation](foundry-deployment-plan.md#runtime-credentials)
and [administrator setup](../README.md#initial-ethelapp-administrator).

### Compute and sizing

App and Flow start at one replica per process on a static application NodePool.
[Shared settings](../config/settings.json) define the provisional node size,
count and replacement headroom. AKS-managed system and surge capacity is
separate and billable; do not remove managed nodes as a cost workaround.
Verify quota, allocation, actual workload capacity and costs independently.

## Control plane and ownership

```mermaid
flowchart LR
    User["Operator"] --> CLI["azethel Bash CLI"]
    User --> UI["Bubble Tea menu"]
    UI -->|tasks and local prompt bridge| CLI
    CLI -->|read settings| Settings["Shared defaults + selected azd environment"]
    CLI -->|infrastructure| AZD["azd + Bicep"]
    CLI -->|workloads| Release["Release scripts + kubectl"]
    AZD --> Azure["Azure foundation"]
    Release --> ACR["ACR builds from reviewed source pins"]
    Release --> K8s["Kubernetes Jobs and workloads"]
    ACR --> K8s
```

| Concern | Source of truth / owner |
|---|---|
| Commands, checks and prompts | [Bash dispatcher](../azethel), [command scripts](../scripts/commands/), Gum and native tools |
| Guided terminal | [Bubble Tea UI](../cmd/azethel-ui/) delegates to [Bash tasks](../scripts/tui-task.sh) through a local Unix-socket prompt bridge |
| Infrastructure | [azd configuration](../azure.yaml), [Bicep](../infra/main.bicep) and guarded `provision`; azd itself is infrastructure-only |
| Application release | [Release orchestration](../scripts/deploy-release.sh), rendered workloads and [Kustomize base](../k8s/base/); do not apply the base as an application release |
| Configuration and source | [Shared defaults](../config/settings.json), selected azd environment and [reviewed source contracts](../config/sources.json) |

Targets and outputs belong to the selected azd environment. Shell target
variables suggest missing values, not overrides of a saved target. Supported
options override shell settings, then saved sizing/regions, then repository
defaults; provision saves effective infrastructure settings. Application and
AI locations each default to Sweden Central and are independently selectable.
Azure CLI and azd logins are separate and must point to the intended identity
and tenant.

## Lifecycle: from target to accepted deployment

```mermaid
flowchart TD
    Target["Select azd environment, subscription and group"] --> Checks["Read-only: diagnose, validate, estimate"]
    Checks --> Decision{"Ready and approved?"}
    Decision -->|No| Fix["Resolve blockers / review costs"]
    Fix --> Checks
    Decision -->|Yes| Provision["Confirm provision<br/>Azure foundation; optional PostgreSQL"]
    Provision --> Verify["validate --deployed<br/>resource state, not app health"]
    Verify --> Prereqs["Review workload prerequisites<br/>including Gateway preview and PostgreSQL"]
    Prereqs --> Check["deploy --check<br/>read-only"]
    Check --> Release["Confirm deploy<br/>build, bootstrap, migrate, roll out"]
    Release --> Ready["Gateway and trusted HTTPS /readyz"]
    Ready --> Browser["Manual browser acceptance"]
    Provision -.->|failure| Recover["Inspect partial changes before retry"]
    Release -.->|failure or interruption| Recover
    Browser -.->|separately approved| Delete["deprovision<br/>whole resource group"]
```

For detailed commands and their confirmation boundaries, follow the
[CLI walkthrough](../README.md#cli-walkthrough) and
[workload runbook](workload-runbook.md). `diagnose`, provider validation and
what-if cannot prove allocation, model compatibility, secret data access or
application health. The retail estimate is partial and is not an invoice.

## Workload release sequence

```mermaid
sequenceDiagram
    actor Operator
    participant CLI as azethel
    participant AKS as AKS / ethel
    participant ACR as ACR Tasks
    participant Deps as PostgreSQL, Key Vault, Blob, Foundry
    Operator->>CLI: deploy --check
    CLI->>AKS: Read target and capabilities
    CLI-->>Operator: Preflight result (no release writes)
    Operator->>CLI: deploy and confirm
    CLI->>AKS: Ensure namespace; acquire release lock
    CLI->>Deps: Ensure App admin credential
    CLI->>ACR: Build reviewed App and Flow source pins
    ACR-->>CLI: Verified image digests
    CLI->>AKS: Apply node pool, private services and bindings
    CLI->>AKS: Run database, migration and credential Jobs
    AKS->>Deps: Check PostgreSQL, Blob and Foundry
    CLI->>AKS: Roll out agents, worker, Flow, App
    CLI->>AKS: Apply HTTPS route; verify Gateway, route and /readyz
    CLI->>AKS: Record release evidence; release lock
    CLI-->>Operator: HTTPS URL; browser acceptance still required
```

Jobs and image builds may continue after a client interruption. Successful
release evidence records the URL and image metadata, not proof of end-to-end
user journeys or of future health. See [rollout details](workload-runbook.md#rollout).

## Updates, retries and recovery

```mermaid
flowchart TD
    Change{"What changed?"} -->|Foundation / settings| Infra["Review target, changes, quota and cost<br/>diagnose / validate"]
    Change -->|App / Flow source or release| Workload["Review pins, compatibility and migrations<br/>deploy --check"]
    Change -->|Foundry key or model| AI["Follow staged Foundry change procedure"]
    Infra -->|Confirm| Reconcile["provision on selected target"]
    Reconcile --> InfraCheck["validate --deployed"]
    Workload -->|Confirm| Deploy["deploy reviewed pins"]
    Deploy --> Accept["Check readiness and browser acceptance"]
    Reconcile -->|Failed / interrupted| Inspect["Inspect phase, Azure state and active operations"]
    Deploy -->|Failed / interrupted| Lock["Inspect release lock, Jobs, pods and ACR Tasks"]
    Lock --> ReconcileState["Wait for writes to stop; reconcile credentials and data"]
    ReconcileState -->|Only if verified stale| Clear["Remove exact stale lock with preconditions"]
    Clear --> Workload
    Inspect -->|Fix blocker; same target| Infra
```

- **Foundation update:** review and confirm `provision` on the selected
  environment. It reconciles infrastructure and synchronizes the Foundry key,
  but does not deploy workloads. A PostgreSQL-enabled first provision may first
  create the foundation without the server to establish Key Vault, then create
  or reuse the password and deploy PostgreSQL. `--skip-postgres` does not delete
  an existing server; use it again if an infrastructure-only environment must
  remain without PostgreSQL, which is otherwise enabled by default. A failure
  can leave resources, settings or role grants behind; Azure deployment
  operations and Activity Log are useful evidence.
- **Workload update:** `deploy --check` can verify alternate source refs, but
  rollout always uses the reviewed pins in [sources.json](../config/sources.json).
  To adopt new sources, review and update their ref, commit and relevant build
  contracts, including the Flow patch and migration compatibility, before
  deploying. Source checks alone do not prove a successful build or compatible
  application. Reruns reuse credentials rather than intentionally rotating
  them, and rerun setup and migrations. Plan for data compatibility and
  potential interruption; there is no automatic rollback. The current Flow
  migration patch is applied only to its specific pinned commit; changing that
  pin requires reviewing the build logic and any equivalent adaptation.
- **Retry:** fix the reported phase on the same target. Do not retry while
  ACR Tasks or Jobs may still be writing. A failed/interrupted workload release
  can retain `azethel-release-lock`; inspect its owner and exact version,
  reconcile any database/Key Vault mismatch, and remove only a verified stale
  lock with UID and resource-version preconditions. Never delete the namespace
  or rerun infrastructure provisioning merely to clear an application failure.
  Follow [recovery](workload-runbook.md#recovery). Provision itself retries
  certain Azure operations-in-progress conflicts with backoff, up to four total
  attempts; other failures require investigation rather than assuming a retry
  is safe.
- **Keys and models:** rotation, provider-file IDs and embedding changes have
  additional constraints. Follow [Foundry rotation and model changes](foundry-deployment-plan.md#rotation-and-model-changes);
  do not assume hot reload or automatic data migration.

Cancellation does not undo Azure or Kubernetes changes. A browser timeout also
does not prove a chat turn failed; inspect persisted results before retrying.

## Deprovision and a new lifetime

```mermaid
flowchart TD
    Review["Verify selected subscription, group, contents and backups"] --> Confirm["Confirm group name"]
    Confirm --> Delete["Delete entire resource group<br/>Azure orders resource removal"]
    Delete --> Absent{"Azure confirms group absent?"}
    Absent -->|No / unknown| Retain["Retain cached outputs; inspect Azure before retry"]
    Absent -->|Yes| Clear["Clear cached deployment outputs<br/>preserve azd environment and logins"]
    Clear --> Purge{"Explicit --purge?"}
    Purge -->|No| Soft["Matching soft-deleted vaults remain"]
    Purge -->|Yes| Eligible["Purge matching eligible azEthel vaults only<br/>protected vaults remain"]
    Soft --> New["Separately confirm provision --create-resource-group<br/>for a new lifetime"]
    Eligible --> New
```

`deprovision` deletes **everything** in the selected group, including unrelated
resources and data. It does not remove external resources or backups, which may
continue to incur charges. Soft-deleted resources can block name reuse. Purge
is opt-in and irreversible, and Azure purge protection cannot be overridden.
The [shared setting](../config/settings.json) for purge protection applies to
new vaults; changing it cannot disable protection on existing vaults. Local
targets and sizing remain; after Azure confirms the old group is absent,
`provision --create-resource-group` can select a fresh group name. A failed
group creation retains its pending target for retry.

## Architecture risk: synchronous browser chat

The pinned App waits for a Flow response at `/api/chat/send`. Its default
upstream send timeout is 780 seconds; Flow allows 660 seconds for the turn plus
45 seconds for persistence. The public Gateway or client may time out first.
Measure this with the [browser checklist](workload-runbook.md#acceptance).
A timed-out browser does not prove that the turn failed. Do not mask it with
automatic retries. A durable asynchronous protocol would be an upstream change;
Front Door's [240-second origin limit](https://learn.microsoft.com/azure/frontdoor/how-to-configure-origin#origin-response-timeout)
does not solve it.
