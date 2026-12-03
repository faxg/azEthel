# Ethel on Azure: AKS Deployment Plan

> **Status:** Revised plan approved. Typer launcher, source contract checks, azd/Bicep infrastructure foundation, staged PostgreSQL secret parameter, Kustomize namespace/static app-node pool, and partial read-only Azure preflight implemented. Foundry provisioning, application workloads, secure DB/bootstrap automation, and full preflight remain incomplete. No Azure deployment or resource changes have been made.  
> **Target:** Development/demonstrator, not production HA  
> **Lifecycle:** Typer CLI, `azd` and clean Bicep, with Kustomize for workloads  
> **ETHEL alignment:** See the [open questions and deviations log](ethel-alignment.md).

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

Revised: 2026-12-02

### Implementation evidence and remaining gates

- Microsoft documents [static NAP NodePools](https://learn.microsoft.com/azure/aks/node-auto-provisioning-node-pools)
  with `replicas` and an exact `karpenter.azure.com/sku-name` requirement.
  This is a candidate for the one D8as_v5 app node; verify support for the
  selected Automatic/Kubernetes version and isolate app scheduling without
  removing managed system/surge capacity. Node replacement may temporarily
  require extra capacity.
- [AKS Automatic custom networking](https://learn.microsoft.com/azure/aks/automatic/quick-automatic-custom-network)
  needs an API-server subnet (at least /28), system and user node subnets,
  and a cluster identity with Network Contributor on the VNet. Include the
  separate delegated PostgreSQL subnet; validate non-overlapping CIDRs.
  `infra/modules/network.bicep` contains these subnets and a linked private
  PostgreSQL DNS zone; it is not wired to an azd entry point. Its fixed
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
- Foundry account/deployment provisioning and the selected model catalog are
  not implemented. Existing-model endpoint/deployment names and provider keys
  are also unverified.
- The pinned App and Flow source contracts require password-based PostgreSQL
  connection strings. The initial Entra-only PostgreSQL draft could not run
  these sources. The current module enables password and Entra authentication,
  keeps the bootstrap administrator Entra-backed, and accepts its password
  only as an azd Key Vault secret reference mapped to a Bicep secure parameter.
  Provisioning is deliberately two-phase: create Key Vault/AKS first, create
  the secret with `azd env set-secret`, then enable PostgreSQL and provision
  again. This avoids plaintext in local environment values or deployment
  outputs. A bootstrap process for migration/runtime roles is still unbuilt.
- `k8s/base` currently contains only the namespace and a static NAP NodePool
  constrained to one on-demand `Standard_D8as_v5` user node. Its Cilium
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

Use **AKS Automatic**, with one dedicated `Standard_D8as_v5` application node
plus Automatic-managed system/surge capacity. It matches ETHEL's reported
demonstrator and uses the upstream Kubernetes contracts without translation.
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
    Flow -->|HTTPS + Key Vault reference| AI[Foundry endpoint]
    Pods[Authorized pods] -->|CSI + workload identity| KV[Key Vault]

```

Storage, Key Vault, and Foundry use public service endpoints protected by
identity and the cluster's known egress path in the demonstrator. PostgreSQL is
private because it carries the primary application data and private VNet access
is straightforward. Private endpoints for every PaaS service are deferred;
adding them initially would multiply DNS zones and failure modes.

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
| Initial node | `Standard_D8as_v5` (8 vCPU / 32 GiB) | Match ETHEL; fail early on known SKU/quota restrictions, no silent downsizing |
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
| Azure OpenAI account or existing endpoint | Embedding and reasoning deployments | Yes |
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
Storage, Key Vault, ACR, and Monitor. It validates the AI region independently
for required model/API support, EU data-zone or regional deployment type, and
quota.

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

- `ethel-runtime`: Blob data access and Key Vault secret read for EthelApp and
  EthelFlow;
- `ethel-bootstrap`: PostgreSQL bootstrap and Key Vault secret write.

Foundry keys remain in Key Vault because the reviewed application contract
expects API-key configuration. Keyless model access can replace that later only
after application support is verified.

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
from an azd Key Vault secret reference. Provisioning is two-phase: create the
Key Vault and AKS without PostgreSQL, create `POSTGRES_ADMIN_PASSWORD` with
`azd env set-secret`, then set `PROVISION_POSTGRES=true` and run `azd provision`
again. The azd environment stores only a Key Vault reference. App and Flow
runtime/migration role passwords still require a Kubernetes bootstrap Job.

This follows Microsoft's current guidance for [azd environment secrets](https://learn.microsoft.com/azure/developer/azure-developer-cli/environment-secrets),
[Bicep Key Vault secure parameters](https://learn.microsoft.com/azure/azure-resource-manager/bicep/key-vault-parameter),
and the [PostgreSQL Flexible Server resource](https://learn.microsoft.com/azure/templates/microsoft.dbforpostgresql/2025-08-01/flexibleservers).

A small, pinned `azethel-bootstrap` image contains only the Azure identity/Key
Vault client, PostgreSQL client, and bootstrap code needed by Jobs. It prevents
secrets from passing through local process arguments, command output, Bicep
outputs, or `azd` environment files.

If a managed Foundry account is deployed, Bicep writes any required account key
directly into Key Vault. Keys are never emitted as deployment outputs.

Kubernetes Secrets are materialized only when an application cannot consume a
CSI-mounted file. They remain derived runtime state; Key Vault is the source of
truth.

---

## 7. Foundry Deployment Modes

`AZURE_AI_MODE`:

| Mode | Behavior |
|---|---|
| `managed` | Provision an Azure OpenAI account and compatible deployments |
| `existing` | Validate user-supplied Azure OpenAI-compatible endpoints and deployment names |
| `disabled` | Allowed only when the selected Ethel configuration does not require model calls |

Default managed deployments:

- embedding: `text-embedding-3-large`, 3072 dimensions;
- reasoning: validate available compatible models, then require an explicit
  selection and persist it; never silently substitute a different model;
- low latency: optional and disabled by default.

Preflight queries current model versions, APIs, deployment SKUs, regional
support, processing scope, and quota across eligible Foundry regions. The
default accepts an EU Data Zone deployment such as `DataZoneStandard`, or a
regional `Standard` deployment whose processing stays in the selected eligible
region. It rejects `GlobalStandard` for the EU Data Boundary profile even when
that SKU offers more capacity. Existing-endpoint mode applies the same
validation rather than assuming an endpoint's Azure region determines its
processing scope.

The selected Foundry region may differ from the application/data region. The
resolved account region, model, version, API, SKU, processing scope, and quota
are recorded in `azd` non-secret state. No model version is hard-coded merely
because it is available during planning.

If the selected reasoning workflow requires Responses/file-input behavior, the
compatibility smoke test must exercise that exact API path; a successful simple
chat-completions call is not an adequate proxy.

---

## 8. Parameters

### 8.1 Required or confirmed once

| Parameter | Recommended initial value | Notes |
|---|---|---|
| `AZURE_ENV_NAME` | chosen by operator | Drives globally unique names |
| `AZURE_LOCATION` | `westeurope` for read-only CLI checks | Must be in the maintained EU Data Boundary allowlist; configure azd separately |
| `AZURE_AI_LOCATION` | `westeurope` for read-only CLI checks | May differ to obtain compatible models and quota |
| `ETHELAPP_SOURCE_URL` | canonical GitLab URL | Public source |
| `ETHELAPP_SOURCE_REF` | Pinned App tag in §1 | Branch, tag, or SHA |
| `ETHELFLOW_SOURCE_URL` | canonical GitLab URL | Public source |
| `ETHELFLOW_SOURCE_REF` | Pinned Flow tag in §1 | Branch, tag, or SHA |
| `AZURE_AI_MODE` | `managed` | `managed`, `existing`, or `disabled` |
| `ETHEL_AUTH_MODE` | existing internal auth | Optional SWITCH OIDC |
| `PROVISION_POSTGRES` | `false` for initial infrastructure; `true` after Key Vault bootstrap | PostgreSQL is a second Bicep phase |
| `POSTGRES_ADMIN_PASSWORD` | azd Key Vault secret reference | Secure parameter only; no plaintext in azd env files or outputs |
| `ETHELAPP_ADMIN_PASSWORD` | operator-chosen secret in Key Vault | Mounted as a short-lived file for the EthelApp admin bootstrap; not a Bicep parameter or output |

### 8.2 Optional tuning

| Parameter | Default | Notes |
|---|---|---|
| Application node | `Standard_D8as_v5`, one node | Validate SKU and quota, including system/surge headroom |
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
| Bash, Python 3.11+, Typer | Bash for root launcher only; Python package installed in a local virtual environment | No global CLI install or shell PATH changes |
| Azure CLI | Pinned supported minimum for the chosen features | 2.94 previously observed |
| Azure Developer CLI | Pin a supported version against the tested project and hooks | Not observed on PATH |
| Git | Required for ref resolution and clean archives | Required |
| `kubectl`, `kubelogin` | Versions compatible with AKS and Entra exec auth | Validate before connecting |
| Docker | Not needed for normal remote builds | Check ACR Tasks eligibility; no silent local-build fallback |

Use `./azethel` from the checkout root. The thin Bash launcher locates the
checkout, selects its existing `.venv` interpreter (POSIX or Windows/Git Bash),
and passes arguments and exit status unchanged. If setup is missing, print
the setup command; do not install dependencies or alter PATH on launch. Use
`pyproject.toml` and pinned dependencies. Keep Python command execution,
validation, and presentation separate enough to test with fake subprocesses.

### 9.2 Subscription checks

Before creating chargeable resources, the same Python preflight used by
`./azethel doctor` and the deployment entry point:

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
10. validates the selected Foundry region, model/API support, EU-boundary
    deployment scope, and quota;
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
settings block deployment. Distinguish quota/permission query failure from a
negative result. Live capacity cannot be guaranteed. `doctor` performs no
registration or other writes; previews and provider registrations require
explicit operator consent. `--dry-run` prints scope and intended work without
mutations, and does not stand in for Azure what-if.

### 9.3 Expected fail-fast conditions

`azd up` stops before partial application deployment when:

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

```mermaid
flowchart LR
    User[Operator] --> CLI[azethel CLI]
    CLI --> Doctor[doctor<br/>tools, auth, project, regions]
    Doctor -->|valid| AZD[Azure Developer CLI]
    Doctor -->|actionable failure| Stop[Stop before Azure changes]

    AZD --> Up[azd up]
    AZD --> AppDeploy[azd deploy ethelapp]
    AZD --> FlowDeploy[azd deploy ethelflow]
    AZD --> Down[azd down]

    Up --> Preflight[Preflight<br/>SKU, quota, models, refs]
    Preflight --> BicepCore[Bicep phase 1<br/>network, AKS, ACR, KV, monitor]
    BicepCore --> Secret[azd env set-secret<br/>PostgreSQL administrator]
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
No button or deployment orchestrator is implemented yet.

### 10.1 `azethel up`

1. `preprovision`: run non-secret preflight and resolve source commits.
2. Provision Bicep phase 1 with `PROVISION_POSTGRES=false`, creating the network,
   AKS, shared services, and Key Vault.
3. Use `azd env set-secret POSTGRES_ADMIN_PASSWORD` to store the server
   administrator credential in Key Vault; set `PROVISION_POSTGRES=true` and
   provision Bicep phase 2.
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

`./azethel down` delegates to `azd down` after showing the exact target and
requiring explicit confirmation. Verify what was removed, including AKS-owned
resources, and report any recoverable data, retained names or residual charges.
No automatic purge. Stop/start is not a first-release requirement.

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
NodePool constrained to an on-demand `Standard_D8as_v5` node. It is not a
workload rollout. Do not apply it until remaining configuration, hostname/TLS,
database bootstrap and measured per-process resource requirements are resolved.

---

## 12. Planned Repository

```text
azEthel/
├── .azure/
│   ├── deployment-plan.md
│   └── ethel-alignment.md
├── azethel
├── azure.yaml
├── pyproject.toml
├── requirements.lock
├── README.md
├── config/
│   ├── eu-data-boundary-regions.txt
│   └── model-requirements.yaml
├── infra/
│   ├── main.bicep
│   ├── main.parameters.json
│   └── modules/
│       ├── acr.bicep
│       ├── aks.bicep
│       ├── foundry.bicep
│       ├── identities.bicep
│       ├── key-vault.bicep
│       ├── monitoring.bicep
│       ├── network.bicep
│       ├── postgres.bicep
│       └── storage.bicep
├── k8s/
│   ├── base/
│   └── overlays/
│       └── azure-demo/
├── bootstrap/
│   ├── Dockerfile
│   ├── requirements.lock
│   └── src/
├── src/azethel/
└── tests/
```

Keep one command runner with bounded timeouts, cancellation, actionable
errors, and secret redaction. Avoid retrying uncertain mutations. Keep prompts
out of automation; use explicit flags and meaningful nonzero exit codes.

---

## 13. Cost Model

Show an estimate before provisioning: Automatic management charges, the D8
node and system/surge compute, disks, Gateway load balancer and public IP,
PostgreSQL and backups, ACR, Storage, logs and model usage in the separately
selected AI region. Separate fixed and usage-based costs; clearly label
unknowns instead of presenting a false total. Bound log retention and use
explicit teardown for disposable environments.

Implementation status: `doctor` and the standalone `estimate` command display
the current on-demand Linux app-node retail price using 730 hours per month.
Other components and the total remain unknown; this is not yet the required
full-footprint estimate. Extend the shared estimator to cover the final
configured resources and stated usage assumptions before using it by default
in future deployment and `--dry-run` paths. Never substitute unverified prices
or claim an incomplete subtotal is the total.

---

## 14. Validation and Acceptance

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

- Confirm the intended Git repository and Azure target.
- Root launcher, Typer CLI, local prerequisites and source-ref checks complete.
  Add Azure context, compatibility, quota and feature checks with IaC.
- Add `azure.yaml`, clean Bicep, and one service deployment path; prove the
  Gateway/HTTPS mode and compatibility of the pinned tools with that path.
- Complete the Kustomize workloads, bootstrap Jobs, prerequisites, and README.

### Phase 3 - Static validation

- Run Python tests (including Windows/Git Bash and Linux launcher smoke),
  Bicep lint/build, Kustomize render validation,
  Kubernetes schema/policy validation, and secret scanning.
- Run Bicep what-if against the selected subscription.

### Phase 4 - Deploy and prove

- Run preflight and show the cost/resource summary.
- Run `azd up`.
- Execute infrastructure, identity, database, storage, model, workload,
  timeout, and public HTTPS tests.
- Exercise both independent deployment paths.
- Exercise `azd down`.

No implementation or Azure deployment begins until this revised plan is
approved.

