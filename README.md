<p align="center">
  <img src="docs/assets/banner.svg" alt="azEthel — EthelApp and EthelFlow on Azure Kubernetes Service" width="100%" />
</p>

<p align="center">
  Deploy <strong>EthelApp</strong> and <strong>EthelFlow</strong> on Azure Kubernetes Service (AKS) with private PostgreSQL, Blob Storage, and Microsoft Foundry models.
</p>

<p align="center">
  <a href="https://portal.azure.com/#create/Microsoft.Template/uri/https%3A%2F%2Fraw.githubusercontent.com%2Ffaxg%2FazEthel%2Fmain%2Finfra%2Fportal%2Fazuredeploy.json">
    <img src="https://aka.ms/deploytoazurebutton" alt="Deploy to Azure" />
  </a>
  &nbsp;
  <a href="https://codespaces.new/faxg/azEthel?quickstart=1">
    <img src="https://github.com/codespaces/badge.svg" alt="Open in GitHub Codespaces" />
  </a>
</p>

<p align="center">
  <a href="https://github.com/faxg/azEthel/actions/workflows/test.yml">
    <img src="https://github.com/faxg/azEthel/actions/workflows/test.yml/badge.svg" alt="Tests" />
  </a>
</p>

<p align="center">
  <a href="#architecture">Architecture</a> ·
  <a href="#cli-walkthrough">CLI Walkthrough</a> ·
  <a href="docs/portal-deployment.md">Portal Guide</a> ·
  <a href="docs/workload-runbook.md">Workload Runbook</a> ·
  <a href="docs/architecture.md">Full Docs</a>
</p>

> [!WARNING]
> **Dev/test only:** not a production or high-availability deployment.
> Provisioning and workload deployment incur Azure charges. Teardown deletes the
> **entire selected resource group** and its data.

## Quick deploy (Azure Portal)

Click **Deploy to Azure** above to provision infrastructure and deploy workloads
directly from the Portal using [shared defaults](config/settings.json) and
[reviewed source pins](config/sources.json) — no local CLI required.

After deployment succeeds, open `APP_URL` and sign in as `ethelapp_admin` using
`ethelapp-admin-password` from `ADMIN_PASSWORD_URL`. See the
[Portal deployment guide](docs/portal-deployment.md) for required permissions,
form inputs, and cleanup.

## Architecture

```mermaid
flowchart LR
    Browser["Browser"] -->|Public HTTPS| GW["Managed Gateway<br/>(aksapp.io)"]
    subgraph AKS["AKS Automatic (ethel)"]
        GW --> App["EthelApp"]
        App -->|Internal API| Flow["EthelFlow"]
    end
    App & Flow -->|TLS| PG[("Private PostgreSQL")]
    Flow -->|Workload Identity| Blob["Blob Storage"]
    Flow -->|Private Link| AI["Microsoft Foundry"]
    KV["Key Vault & ACR"] -.->|Secrets & images| AKS
```

Only **EthelApp** is exposed over public HTTPS. See
[Architecture](docs/architecture.md) for networking, identities, sizing, and
configuration details.

## CLI walkthrough

Click **Open in GitHub Codespaces** above (or open locally in VS Code with
**Dev Containers: Reopen in Container**). All pinned tools and the terminal UI
are preinstalled.

Prefer an interactive menu? Run `./azethel menu` to step through the workflow
with guided prompts, or follow the steps below from the repository root.

### 1. Sign in and select a target

Sign in to Azure CLI and `azd` with the same account and tenant, then create or
reuse a dedicated resource group (replace `rg-my-ethel` with your own name).
`create-or-use` prompts interactively to choose or create an `azd` environment,
confirm the target, and save it. Application (`--location`) and AI
(`--ai-location`) regions independently default to `swedencentral` from
[config/settings.json](config/settings.json):

```bash
./azethel az login --use-device-code
./azethel azd auth login --use-device-code
./azethel create-or-use rg-my-ethel
```

### 2. Run read-only checks

Verify prerequisites, source pins, regional quotas, Bicep validation, and
approximate partial monthly retail costs without changing Azure resources. Stop
if a check reports `FAIL` or `UNKNOWN`. If the deployment preview is `UNKNOWN`
only because `DefaultDomainPreview` is not registered, it explicitly omits
managed HTTPS; `provision` can register the feature after confirmation and then
validate the enabled template before deployment:

```bash
./azethel diagnose
./azethel validate
./azethel estimate
```

### 3. Provision infrastructure *(billable)*

Review the target, regions, models, and AKS admin recipient, then confirm
interactively to provision AKS, private PostgreSQL, Blob Storage, Key Vault,
ACR, and Microsoft Foundry. Provisioning also merges and verifies the required
PostgreSQL extensions, registers the subscription-wide AKS preview feature when
needed, and enables managed HTTPS/Gateway API. Application workloads are not
deployed here. It grants the deployer the project-scoped **Foundry User** role
by default; append `--skip-foundry-user-role` to opt out:

```bash
./azethel provision
./azethel validate --deployed
```

`--skip-foundry-user-role` leaves an existing project assignment untouched.
Use `--remove-foundry-user-role` only when intentionally revoking the deployer
grant; it is included in the provisioning confirmation and can be automated
with `--yes`.

### 4. Deploy workloads

Run the read-only preflight first to verify the provisioned prerequisites, then
confirm the billable rollout:

```bash
./azethel deploy --check
./azethel deploy
```

Open the printed HTTPS URL and sign in as `ethelapp_admin` using
`ethelapp-admin-password` from Key Vault. See the
[acceptance checklist](docs/workload-runbook.md#acceptance) to test chat and
document retrieval.

### 5. Tear down *(destructive)*

Delete the **entire selected resource group** and all of its data after typing
the group name to confirm (add `--purge` to permanently remove eligible
soft-deleted azEthel Key Vaults and Cognitive Services/Foundry accounts; see
[Teardown](docs/architecture.md#teardown)):

```bash
./azethel deprovision
```

Run `./azethel --help` (or `./azethel <command> --help`) for all commands and
flags, or see [Architecture](docs/architecture.md#local-environment-and-prerequisites)
for local (non-container) setup, options, automation, and testing.

## Documentation

| Guide | Covers |
|---|---|
| [Architecture](docs/architecture.md) | Topology, networking, identities, repository layout, CLI reference, and validation |
| [Portal deployment](docs/portal-deployment.md) | Deploy to Azure form, permissions, recovery, and template maintenance |
| [Workload runbook](docs/workload-runbook.md) | Prerequisites, releases, admin credentials, recovery, and acceptance |
| [Foundry integration](docs/foundry-integration.md) | Model deployments, private endpoint, and key rotation |
| [Shared defaults](config/settings.json), [Source pins](config/sources.json) & [EU regions](config/eu-data-boundary-regions.txt) | Default regions, sizing, EU allowlist, and reviewed upstream refs |
