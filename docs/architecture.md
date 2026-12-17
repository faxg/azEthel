# Architecture

azEthel runs EthelApp and EthelFlow on AKS Automatic in a dedicated Azure
resource group. It is a single-replica dev/test deployment without high availability.

## Deployed target architecture

Infrastructure provisioning and workload releases are separate operations.
Workloads require private PostgreSQL and the managed `aksapp.io` DNS/TLS preview.
An infrastructure-only deployment can omit PostgreSQL with `--skip-postgres`.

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

Only App has a public route. Flow uses Kubernetes DNS and ClusterIP Services.
Ingress policies default to deny, with required internal and Gateway traffic
allowed. There is no HTTP or customer-domain fallback.

### Network and data boundaries

| Boundary | Implementation and consequence |
|---|---|
| Browser to App | Managed Gateway, DNS, and TLS; App authentication is required. |
| AKS network | Azure CNI Overlay with Cilium; separate API-server, system, and user subnets. Retain the API subnet delegation. |
| PostgreSQL | Private delegated subnet and DNS. Entra bootstrap creates migration owners, runtime roles, `vector`, and `uuid-ossp`; applications use password DSNs over TLS. |
| Foundry | Public access disabled; private endpoint in the AKS user subnet and linked OpenAI private DNS. The AI region is independent of the application region. Private Link does not determine processing residency. |
| ACR, Blob and Key Vault | Public Azure service endpoints with authenticated access, not Private Link. Registry anonymous pulls and Blob anonymous/shared-key access are disabled. |
| Observability | Container Insights sends data to Log Analytics. Local CLI logs under `.azure/changes/` are not Azure audit logs. |

The VNet uses `10.77.0.0/16`, with API `10.77.0.0/28`, system
`10.77.0.64/26`, user `10.77.1.0/24`, and PostgreSQL `10.77.2.0/27`.
The AKS pod CIDR is `10.244.0.0/16`; the service CIDR is `10.0.0.0/16`.
Check for CIDR overlap before connecting networks. See [network.bicep](../infra/modules/network.bicep) and
[aks.bicep](../infra/modules/aks.bicep) for the source of truth.

### Identity and secrets

| Identity | Access |
|---|---|
| Deployer | Foundry OpenAI User and, by default, AKS Cluster Admin; needs role-assignment permission |
| Cluster managed identity | Network Contributor on the VNet |
| Kubelet managed identity | AcrPull on the registry |
| Runtime Workload Identity (`ethel-runtime`) | Blob Data Contributor and Key Vault Secrets User |
| Bootstrap Workload Identity (`ethel-bootstrap`) | Key Vault Secrets Officer and PostgreSQL Entra bootstrap |

`AKS_CLUSTER_ADMIN_PRINCIPAL_ID` selects another Entra **object ID** for AKS
administration. A saved override takes precedence over a shell value; changing
it does not revoke previous grants.

Key Vault holds PostgreSQL and App administrator passwords and the Foundry
account key. azd stores secret references, not plaintext values. Pods use
Workload Identity for Azure access; Flow model requests use the account key.
Vault roles are vault-scoped, not per-secret: restrict Kubernetes Secret reads
and pod create/exec permissions.

Provisioning can repair access only for the verified deployer on the selected
vault. `--fix-key-vault-access=false` disables repair; legacy access-policy
repair requires `--fix-key-vault-access`. See
[Foundry credentials](foundry-integration.md#runtime-credentials) and
[App administrator setup](../README.md#initial-ethelapp-administrator).

### Compute and sizing

App and Flow use one replica per process on a static application NodePool.
[Shared settings](../config/settings.json) define node sizing and replacement
headroom. Change the node SKU, vCPU count, and retail meter together.
AKS-managed system and surge nodes are separate and billable; do not remove
them to reduce costs. Verify quota, allocation, and workload capacity separately.

## Control plane and ownership

| Concern | Source of truth / owner |
|---|---|
| Commands, checks and prompts | [Bash dispatcher](../azethel), [command scripts](../scripts/commands/), Gum and native tools |
| Guided terminal | [Bubble Tea UI](../cmd/azethel-ui/) delegates to [Bash tasks](../scripts/tui-task.sh) through a local Unix-socket prompt bridge |
| Infrastructure | [azd configuration](../azure.yaml), [Bicep](../infra/main.bicep) and guarded `provision`; azd itself is infrastructure-only |
| Application release | [Release orchestration](../scripts/deploy-release.sh), rendered workloads and [Kustomize base](../k8s/base/); do not apply the base as an application release |
| Configuration and source | [Shared defaults](../config/settings.json), selected azd environment and [reviewed source contracts](../config/sources.json) |

The Bash CLI owns Azure operations and configuration; the Bubble Tea menu
delegates to it. Targets and outputs belong to the selected azd environment.
Shell target variables do not override saved targets. For sizing and regions,
precedence is `options > shell > saved azd settings > repository defaults`.
Application and AI regions independently default to Sweden Central.
Azure CLI and azd have separate logins.

## Updates, retries and recovery

- **Infrastructure:** run `diagnose` and `validate`, review what-if and costs,
  then confirm `provision` on the same target and run `validate --deployed`.
  Repeat `--skip-postgres` if the environment must remain without PostgreSQL.
- **Workloads:** follow the [release procedure](workload-runbook.md#updating-the-release).
  `provision` does not update App or Flow; `deploy` does not repair infrastructure.
- **Keys and models:** follow [Foundry rotation and model changes](foundry-integration.md#rotation-and-model-changes).

Neither path provides automatic rollback or zero downtime. After failure or
cancellation, inspect active operations before retrying. Use Azure deployment
operations and Activity Log for infrastructure failures; use the
[recovery procedure](workload-runbook.md#recovery) for workload locks and credentials.

## Operational limits

- `/readyz` verifies HTTPS readiness, not user journeys or throughput. Use the
  [browser acceptance checklist](workload-runbook.md#acceptance).
- Browser chat is synchronous. App's upstream timeout is 780 seconds; Flow
  allows 660 seconds plus 45 seconds for persistence. The Gateway or browser
  can time out first. Check persisted results before retrying a request.
- [Teardown](../README.md#4-optionally-delete-the-smoke-test-group) deletes the
  whole group. External resources and backups remain; soft-deleted vaults can
  block name reuse. Purge protection cannot be disabled on an existing vault.
