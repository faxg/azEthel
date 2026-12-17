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

The four user-assigned identities deliberately retain the resource group's
region through the `identityLocation` parameter. Azure does not support moving
these identities between regions; changing this value for an existing
environment requires a staged migration that creates replacement identities,
restores role assignments and federated credentials, switches AKS consumers,
and only then removes the old identities.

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
[App administrator setup](workload-runbook.md#initial-ethelapp-administrator).

### Compute and sizing

App and Flow use one replica per process on an untainted static Karpenter
`NodePool` (`ethel-application`, defaulting to 1 `Standard_D2as_v6` node — 2
vCPU / 8 GiB — with a maximum of 2 nodes for replacement surge headroom).
Leaving `ethel-application` untainted allows the managed `approuting-istio`
Gateway proxies to co-locate on that single already-Ready user node instead of
triggering Karpenter's `default` pool to spin up a second user VM. PostgreSQL
defaults to `Burstable` `Standard_B2s` (2 vCore, 4 GiB, 414 available user
connections) with 32 GB storage; ACR (`Basic`), Key Vault (`standard`), Storage
(`Standard_LRS`), and Log Analytics (`PerGB2018`) already use their lowest tiers.
[Shared settings](../config/settings.json) define node and storage sizing.
Change the node SKU, vCPU count, and retail meter together. AKS Automatic's
Microsoft-managed `system-surge` pool is separate and can still provision a
billable VM for critical add-ons; do not delete it to reduce costs. Verify
quota, allocation, and workload capacity separately.

#### Future cost and footprint options

These findings were recorded during minimal-cost review for future stages:

- **Lower-cost AKS Base Free tier (not currently default):** Staying on AKS
  Automatic (`Standard`) adds ~$116.80/month for the hosted control plane plus
  a per-vCPU surcharge (~$14.88/month for 2 vCPUs in Sweden Central). Moving to
  AKS `Base` / `Free` ($0 control plane, $0 vCPU surcharge) would move
  `kube-system`, Container Insights (`ama-logs`), and `approuting-istio`
  (`istiod`, 2 replicas × ~500m CPU / 2 GiB RAM) onto customer nodes, raising
  single-node scheduling demand to ~3.0–3.2 vCPUs and ~7.3–7.8 GiB RAM. That
  requires at least a single 4 vCPU / 16 GiB node (for example
  `Standard_D4as_v6`, ~$142/month in Sweden Central — ~60 USD/month lower than
  the current AKS Automatic subtotal, at the tradeoff of self-managing system
  nodes, upgrades, and add-ons). Note also that older `v5` families such as
  `standardDASv5Family` may carry 0 default vCPU quota in newer subscriptions,
  whereas `standardDav6Family` (`D*as_v6`) has default regional quota.
- **Why PostgreSQL `Standard_B1ms` is not the default:** `Standard_B1ms`
  (~$14.53/month vs. ~$29.05/month for `Standard_B2s`) exposes only 35 user
  connections (50 max minus 15 Azure-reserved), which is too tight for 14
  concurrent App/Flow pods.
- **Larger footprints (later stage):** Multi-node/HA deployments, dedicated
  tainted user node pools (`Standard_D4as_v6`+ / `Standard_D4als_v6`+),
  `GeneralPurpose` PostgreSQL (`Standard_D2s_v3`+ with 128 GB+ storage and HA),
  and higher workload replica counts are deferred to a later stage.

## Control plane and ownership

| Concern | Source of truth / owner |
|---|---|
| Commands, checks and prompts | [Bash dispatcher](../azethel), [command scripts](../scripts/commands/), Gum and native tools |
| Guided terminal | [Bubble Tea UI](../cmd/azethel-ui/) delegates to [Bash tasks](../scripts/tui-task.sh) through a local Unix-socket prompt bridge |
| Infrastructure | [azd configuration](../azure.yaml), [Bicep](../infra/main.bicep) and guarded `provision`; azd itself is infrastructure-only |
| Application release | [Release orchestration](../scripts/deploy-release.sh), rendered workloads and [Kustomize base](../k8s/base/); do not apply the base as an application release |
| Configuration and source | [Shared defaults](../config/settings.json), [EU region allowlist](../config/eu-data-boundary-regions.txt), selected azd environment and [reviewed source contracts](../config/sources.json) |

### Repository layout

| Path | Role |
|---|---|
| [azethel](../azethel) | Main shell CLI entrypoint (Bash 4.4+) and raw `az`/`azd` passthrough |
| [config/](../config/) | Shared non-secret defaults (`settings.json`), pinned upstream contracts (`sources.json`), and EU region policy |
| [scripts/](../scripts/) | Core CLI runtime, command modules (`commands/`), `jq` rules (`filters/`), deploy/Portal helpers, and Python AKS Job scripts |
| [cmd/azethel-ui/](../cmd/azethel-ui/) | Full-screen Bubble Tea TUI (`./azethel menu`) bridging prompts back to Bash |
| [infra/](../infra/) | Foundation Bicep (`main.bicep`, `modules/`) and Deploy to Azure Portal wrapper (`portal/`) |
| [k8s/](../k8s/) | Static `ethel` namespace/NodePool Kustomize base and Foundry/HTTPS render templates |
| [tests/](../tests/) | ShellCheck/Bats/Python/Go test runner (`run.sh`) and offline test suites |

The Bash CLI owns Azure operations and configuration; the Bubble Tea menu
delegates to it. Targets and outputs belong to the selected azd environment.
Shell target variables suggest missing values and do not override saved targets.
For sizing and regions, precedence is
`options > shell > saved azd settings > repository defaults`.
Application (`--location`) and AI (`--ai-location`) regions
independently default to Sweden Central (`swedencentral`). `provision` saves
effective infrastructure settings; read-only checks do not. Azure CLI and azd
have separate login caches.

### Local environment and prerequisites

The [Dev Container](../.devcontainer/) installs pinned tools, persists Azure
CLI and azd logins in private container volumes, and runs fast checks (including
the terminal UI build) on creation. Rebuild it after changing tool pins. No
Docker socket or host credential directory is mounted. Keep ignored `.azure/`
state private and preserve it between runs; starting the CLI does not sign in
or provision resources.

Outside a container, install Bash 4.4+, jq 1.6+, GNU coreutils, Git, and curl.
[Gum](https://github.com/charmbracelet/gum) provides terminal styling and
interactive confirmations. Install
[Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) 2.86.0+
with [Bicep](https://learn.microsoft.com/azure/azure-resource-manager/bicep/install),
[azd](https://aka.ms/install-azd),
[kubectl](https://kubernetes.io/docs/tasks/tools/), and
[kubelogin](https://azure.github.io/kubelogin/install.html) for Azure
operations. Provisioning needs OpenSSL; workload rollout also uses `tar` and
`envsubst`. Help and version do not need Azure tools. Build the optional
terminal UI with `bash scripts/build-tui.sh` (Go 1.26+).

### CLI modes, options, and automation

| Command | Impact | Purpose |
|---|---|---|
| `diagnose` | Read-only | Check local tools, EU application and AI regions, source pins, Azure quotas/SKUs, and what-if preview |
| `refs` | Read-only | Fetch and verify pinned (or `--app-ref`/`--flow-ref`) EthelApp and EthelFlow source contracts |
| `estimate` | Read-only | Look up an approximate, partial monthly USD Azure retail estimate |
| `validate` | Read-only (saves missing target only on interactive confirmation) | Validate Bicep parameters against Azure; `--deployed` verifies live foundation resources |
| `create-or-use <group>` | Creates named group only on confirmation | Create or reuse a resource group and save it as the `azd` target |
| `provision` | **Billable** (confirms first) | Provision AKS, Foundry, Key Vault, ACR, Storage, and optional PostgreSQL; grant the deployer Foundry User by default and configure managed HTTPS/Gateway API and PostgreSQL extensions |
| `deploy --check` | Read-only | Verify saved foundation outputs, secret metadata, AKS Gateway/domain readiness, and source pins |
| `deploy` | **Billable** (confirms first) | Build pinned images, prepare databases/credentials, roll out App and Flow, and publish HTTPS (`--reset-admin-password` resets login only) |
| `deprovision` | **Destructive** (typed group name) | Delete the entire selected resource group and all its data (`--purge` removes eligible soft-deleted vaults and Cognitive Services/Foundry accounts) |
| `menu` / `ui` | Interactive | Full-screen guided terminal UI wrapping the commands above |
| `az ...` / `azd ...` | Unchecked passthrough | Run the installed Azure tool unchanged without azEthel gates |

- **Guided terminal UI (`menu`, alias `ui`):** steps through sign-in, targets,
  regions, checks, cost estimates, provisioning, and workload deployment.
  Provisioning requires readiness to pass in the same session; provisioning and
  rollout each ask for confirmation. Use arrows and Enter to navigate, Esc to
  cancel or go back, and `q` to quit when idle. Results are session-local;
  confirmed settings persist.
- **Infrastructure options:** `--skip-postgres` omits PostgreSQL (and never
  deletes an existing server). `diagnose` validates both `--location` and
  `--ai-location` against [config/eu-data-boundary-regions.txt](../config/eu-data-boundary-regions.txt);
  `diagnose` reads `DefaultDomainPreview` state to select the managed HTTPS
  what-if parameter; `diagnose --managed-domain` also reports feature state and
  checks the AKS preview extension without changing either.
  `provision` requests explicit confirmation before registering the
  subscription-wide AKS preview feature when needed, then configures managed
  HTTPS/Gateway API and merges PostgreSQL `uuid-ossp`/`vector` allowlisting
  without removing existing extensions. It grants the deploying identity
  project-scoped Foundry User by default. `--skip-foundry-user-role` avoids
  creating the assignment while preserving an existing grant;
  `--remove-foundry-user-role` explicitly removes that project-scoped grant
  after confirmation. `--skip-postgres` omits PostgreSQL. `validate`
  compiles Bicep with an inert password and can select/save missing targets
  after confirmation; `validate --deployed` checks resource existence and
  provisioning state, not workloads or full drift. `create-or-use <group>`
  applies `--location` only when creating a new group.
  `provision --create-resource-group` reuses an existing saved group or chooses
  a fresh `rg-<prefix>-<unique>` name after confirming absence (failed creation
  retains the pending target for retry).
- **Cost estimates:** `estimate` reports **partial USD retail costs**,
  including PostgreSQL even when inspecting an infrastructure-only setup. AI
  usage, extra/surge nodes, Gateway, networking, and other usage charges are
  excluded; the total remains `UNKNOWN`. Validation, what-if, and estimates do
  not prove allocation, model compatibility, secret access, or app health.
- **Output and scripting:** interactive output shows the CLI version and Azure
  Dashboard link. `--verbose` adds diagnostics and change summaries (private
  operation logs are kept under `.azure/changes/`). `--no-color` / `NO_COLOR`
  and `--no-progress` disable color and animation; redirected output is plain.
  `diagnose`, `refs`, `estimate`, and `version` support `--output json`
  (`diagnose` and `refs` exit nonzero on FAIL or UNKNOWN; usage errors exit 2).
  Use `--yes` only for explicitly approved noninteractive changes. Generate
  completions with `./azethel completion bash|zsh|fish|powershell`.
- **Raw tool passthrough:** `./azethel az ...` and `./azethel azd ...` run the
  underlying tool unchanged, **bypassing azEthel checks and confirmations**.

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

### Teardown

`./azethel deprovision` deletes the **entire selected resource group**,
including unrelated resources and data, after typing the group name to confirm.
Deletion preserves the azd environment and logins; cached outputs are cleared
only after Azure confirms the group is absent. Nothing is purged by default.
`--purge` irreversibly removes matching eligible soft-deleted azEthel Key
Vaults and Cognitive Services/Foundry accounts; purge-protected vaults remain,
and purge protection cannot be disabled on an existing vault. External
resources and backups may still incur costs.

## Operational limits

- `/readyz` verifies HTTPS readiness, not user journeys or throughput. Use the
  [browser acceptance checklist](workload-runbook.md#acceptance).
- Browser chat is synchronous. App's upstream timeout is 780 seconds; Flow
  allows 660 seconds plus 45 seconds for persistence. The Gateway or browser
  can time out first. Check persisted results before retrying a request.
- [Teardown](#teardown) deletes the whole group. External resources and backups
  remain; soft-deleted vaults and Cognitive Services/Foundry accounts can block
  name reuse or retain model quota until purged or expired.

## Local validation and versioning

Tests require ShellCheck, Bats-core 1.5+, util-linux `script`, and `envsubst`
in addition to the CLI tools. Deploy tests need Python 3; terminal tests need
Go 1.26+. These checks do not provision resources:

```bash
bash tests/run.sh                       # lint and fast tests
bash tests/run.sh tests/deploy.bats     # deploy checks, including bootstrap unit tests
bash tests/run.sh tests/terminal.bats   # focused Go build/tests and terminal checks
az bicep build --file infra/main.bicep --stdout >/dev/null
kubectl kustomize k8s/base >/dev/null
```

Use the smallest relevant test selection; see [validation guidance](../AGENTS.md).
`--all` is reserved for explicit full validation or a merge/release gate. The
CLI uses [Semantic Versioning](https://semver.org/); releases update
`cli_version` in [azethel](../azethel). The `0.x` API is unstable.
