# azEthel architecture

azEthel is an isolated dev/test installation, not a production or
high-availability deployment. It uses AKS Automatic because the pinned
EthelApp and EthelFlow releases ship Kubernetes-oriented build, migration,
service discovery, and worker contracts.

## Relationship to the upstream demonstrator

The upstream demonstrator was reported as AKS Automatic with a dedicated
`Standard_D8as_v5` node, one App and 13 Flow deployments, Kustomize,
digest-pinned images and migration Jobs. It uses private PostgreSQL, ACR,
Azure OpenAI, Blob, Key Vault, Workload Identity/CSI and Azure Monitor. These
are comparison inputs, not verified upstream deployment state, sizing or
availability evidence.

| Upstream design | azEthel baseline |
|---|---|
| Terraform and private manifests | Self-contained azd/Bicep foundation and Kustomize-based shell rollout |
| Dedicated `Standard_D8as_v5` node | Smaller app node from [shared settings](../config/settings.json), separate from AKS-managed system/surge nodes |
| Managed Gateway with cert-manager | Managed `aksapp.io` DNS and TLS with explicit preview approval; no HTTP or customer-domain fallback in the CLI |
| Published images and internal promotion process | ACR builds from [reviewed source pins](../config/sources.json), verified digests, no GitOps or promotion controller |
| PostgreSQL auth details unconfirmed | Entra bootstrap plus password DSNs required by the pinned applications |
| Separate staging/production planned | One isolated dev/test environment, no production or HA claims |

Capacity, compatibility and browser behavior remain unverified; follow the
[workload runbook](workload-runbook.md#acceptance) before treating the
deployment as accepted or repeatable.

## Runtime and trust boundaries

```mermaid
flowchart LR
    Browser["Browser"]
    ACR["Azure Container Registry"]
    Vault["Key Vault"]
    Blob["Blob Storage"]
    PG[("Private PostgreSQL")]
    Foundry["Foundry OpenAI account"]
    Logs["Log Analytics"]

    subgraph AKS["AKS Automatic / ethel namespace"]
        Gateway["Managed HTTPS Gateway"]
        App["EthelApp"]
        Flow["EthelFlow main, 11 agents, and derivation worker"]
        Jobs["Bootstrap, migration, and smoke Jobs"]
    end

    Browser -->|HTTPS| Gateway --> App
    App -->|Internal API| Flow
    App -->|TLS| PG
    Flow -->|TLS| PG
    Flow -->|Workload Identity| Blob
    Flow -->|Private Link and API key| Foundry
    Vault -->|CSI mounts and Secret references| App
    Vault -->|CSI mounts and Secret references| Flow
    Jobs --> PG
    Jobs --> Vault
    ACR -->|Digest-pinned images| AKS
    AKS -->|Container Insights| Logs
```

- Only App has an external route. Flow uses Kubernetes DNS and ClusterIP
  Services. Ingress policies default to deny and allow required internal and
  Gateway traffic. There is no HTTP fallback.
- AKS uses managed Entra, Azure RBAC, disabled local accounts, Azure CNI Overlay
  with Cilium, and custom API-server, system, and user subnets. Keep the
  API-server subnet delegation when reconciling. Check CIDR overlap before
  connecting the VNet to other networks.
- PostgreSQL uses a delegated private subnet and private DNS. It supports
  Entra for bootstrap and password DSNs for the pinned applications. Bootstrap
  installs `vector` and `uuid-ossp` and prepares separate migration owners and
  runtime roles. Foundry uses a private endpoint in the AKS user subnet and
  linked OpenAI private DNS. ACR, Blob, and Key Vault use public Azure service
  endpoints with authenticated access; Blob does not allow anonymous access.
- The kubelet identity pulls from ACR. A separate runtime identity accesses
  Blob and reads vault secrets; the bootstrap identity prepares database and
  workload credentials. Both use AKS OIDC federation with explicit service
  accounts. No Azure client secret is needed in pods. Flow still needs a
  [Foundry account key](foundry-deployment-plan.md#runtime-credentials).
- App and Flow start at one replica per process on the static application
  NodePool. [Shared settings](../config/settings.json) define size, nodes and
  replacement headroom; AKS manages its own system and surge capacity
  separately. Check quota, allocation, and workload sizing before deploying.

## Lifecycle and ownership

```mermaid
flowchart LR
    Target["Select azd target"] --> Preflight["diagnose / validate"]
    Preflight --> Provision["Confirm provision"]
    Provision --> Infrastructure["Bicep infrastructure"]
    Infrastructure --> Deployed["validate --deployed"]
    Deployed --> Check["deploy --check"]
    Check --> Rollout["Confirm deploy"]
    Rollout --> Release["Images, jobs, workloads, HTTPS"]
    Release --> Browser["Browser acceptance"]
    Infrastructure -.-> Remove["Confirm group deletion separately"]
```

| Layer | Owner |
|---|---|
| Commands and checks | [Bash dispatcher](../azethel), Gum, jq and native tools |
| Full-screen setup | [Bubble Tea](../cmd/azethel-ui/), delegating to [Bash tasks](../scripts/tui-task.sh) through a local Unix-socket prompt bridge |
| Foundation | [azd](../azure.yaml), [Bicep](../infra/main.bicep) and the guarded [provisioning commands](../scripts/commands/provision.sh) |
| Workload release | [Kustomize base](../k8s/base/) plus [release rendering and orchestration](../scripts/deploy-release.sh), separate from azd |
| Nonsecret configuration | [Shared defaults/sizing](../config/settings.json), [EU region policy](../config/eu-data-boundary-regions.txt), and [pinned source contracts](../config/sources.json) |

`provision` builds the foundation before creating optional PostgreSQL. Bicep
orders networking and shared services before their consumers, and workload
federation follows the AKS OIDC issuer. Secrets go to Key Vault, not Bicep
outputs or azd plaintext. Provider registration and permission changes require
confirmation; neither a preview nor a failed deploy is a rollback.

The default AKS administrator is the verified deployer. To designate a different
recipient, set `AKS_CLUSTER_ADMIN_PRINCIPAL_ID` to the tenant's Entra object ID,
not an application/client ID. A saved override takes precedence over a shell
value. The deployer still needs role-assignment permission and receives the
Foundry OpenAI User role; changing the AKS recipient does not revoke earlier
grants. A Key Vault RBAC repair applies only to the deployer and selected
vault. `--fix-key-vault-access=false` disables repair; legacy access-policy
repair requires `--fix-key-vault-access` explicitly.

`deprovision` deletes the entire selected group, not just this application. It
does not purge retained vaults unless asked. The shared setting
`KEY_VAULT_ENABLE_PURGE_PROTECTION` opts new vaults into irreversible protection;
changing the default cannot disable protection on existing vaults.

## Architecture risk: synchronous browser chat

The pinned App waits for a Flow response at `/api/chat/send`. Its default
upstream send timeout is 780 seconds; Flow allows 660 seconds for the turn plus
45 seconds for persistence. The public Gateway or client may time out first.
Measure this with the [browser checklist](workload-runbook.md#acceptance).
A timed-out browser does not prove that the turn failed. Do not mask it with
automatic retries. A durable asynchronous protocol would be an upstream change;
Front Door's [240-second origin limit](https://learn.microsoft.com/azure/frontdoor/how-to-configure-origin#origin-response-timeout)
does not solve it.
