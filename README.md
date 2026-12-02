# azEthel

azEthel is a standalone AKS demonstrator for EthelApp and EthelFlow. The
[deployment plan](.azure/deployment-plan.md) and
[ETHEL alignment log](.azure/ethel-alignment.md) describe the target. No Azure
deployment has been run.

See the [development handoff](HANDOFF.md) for what to resume next and the
proposed VS Code Dev Container.

The Typer CLI, azd/Bicep foundation, source-ref checks, read-only Azure
preflight, and Kustomize namespace/static app-node pool exist. Application
workloads, Foundry deployment, and bootstrap are not ready: the ETHEL-owned
model/derivation configuration, database role/bootstrap contract, public
hostname/TLS inputs, and measured per-process resource settings are unresolved.
Do not apply the Kustomize overlay yet; its static `Standard_D8as_v5` node pool
can incur charges.

## CLI setup

Install Python 3.11+. From the checkout root in Bash (Git Bash on Windows):

```bash
python -m venv .venv
python -m pip --python .venv install -r requirements.lock -e .
./azethel --help
./azethel doctor --check-refs
./azethel refs --app-ref refs/heads/sd/demonstrator --flow-ref refs/heads/sd/demonstrator
```

The root launcher uses the checkout's `.venv`; no activation or PATH changes
are needed. `doctor` fails closed for missing tools, files, source refs, and
known readiness failures. It does not authenticate, register providers or
features, or write to Azure. `refs` verifies independently selected branches,
tags or full commit SHAs in temporary Git repositories and checks required
build/bootstrap files and documented build/process markers. This verifies
source layout, not image build success or runtime compatibility.

### One CLI for azEthel and Azure tools

Help includes a one-line ASCII `azEthel` banner. In an interactive terminal, native
`doctor`, `refs`, and `estimate` commands show a banner and ASCII-spinner
progress on stderr while checks, source fetches, or pricing requests run.
Redirected output stays plain, with no animation or runtime banner.

Use the installed Azure CLIs through the same entry point:

```bash
./azethel az login
./azethel az account show --output json
./azethel az aks list --output table
./azethel azd auth login
./azethel azd env list
./azethel azd --help
```

`az` and `azd` forward all following arguments, including `--help`, to the
installed tool. They inherit the working directory, environment, and standard
streams so native progress, login prompts, confirmation prompts, and JSON
output work normally. They preserve the tool's exit code (signal termination
uses the conventional `128 + signal` code), and emit no azEthel banner or
spinner. Missing tools fail with an installation message; azEthel does not
install them automatically.

These are **raw passthrough commands**, not the planned guarded deployment
workflow: `./azethel azd provision`, `./azethel azd up`, and
`./azethel azd down` perform the same potentially chargeable or destructive
operations as their native counterparts, without running `doctor` first.
The deployment gates and two-phase secret setup below still apply; application
deployment is not ready.

For optional, read-only subscription checks, explicitly select both regions
and resource requirements:

```bash
./azethel doctor --check-refs --check-azure \
  --location westeurope --ai-location westeurope \
  --kubernetes-version 1.36 --postgres-version 16 \
  --postgres-sku-name Standard_D2s_v3 --postgres-sku-tier GeneralPurpose \
  --ai-mode existing
```

Replace the example selections with values that have been verified for your
subscription and workload. The checks compare the active Azure CLI subscription
and tenant with the selected azd environment's configured targets. Missing
targets are reported as `UNKNOWN`, mismatches as `FAIL`, and IDs are never
printed; the check does not switch either context. They inspect provider
registrations, AKS versions, the app VM SKU and regional/family vCPU usage, and
the PostgreSQL SKU list.
Known AKS Automatic regional support, PostgreSQL version/pgvector support,
provider quota, system/surge capacity, permissions, AI compatibility, live
allocation, and workload configuration can remain `UNKNOWN`. A successful
quota/SKU check never guarantees capacity. The managed-domain preview check
(`--managed-domain`) does not grant consent, install extensions, or register
anything. No command silently changes refs, sizes, regions, providers, or
features.

`doctor` also shows a monthly Azure retail cost estimate. Run the same
read-only estimate separately with `./azethel estimate --location westeurope`,
or omit `--location` to use the selected azd environment's region. It prices
one Linux `Standard_D8as_v5` app node and includes currently matchable AKS
Automatic charges, ACR Basic, 50 GB of Hot LRS Blob data, 5 GB of monthly Log
Analytics ingestion, and 128 GB of PostgreSQL storage. PostgreSQL compute is
included only when both `--postgres-sku-name` and `--postgres-sku-tier` are
provided, or set in the azd environment. It reports a partial subtotal only
for items whose current retail prices are unambiguous. The total remains
`UNKNOWN`: Gateway/load balancer/public IP, networking, extra or surge nodes,
excess backup, Key Vault operations, ACR build/image usage beyond Basic
allowances, and AI model deployment and usage are not included. Assumptions
include 730 hours per month, no customer charge for AKS Automatic system nodes,
and sufficient PostgreSQL backup allowance.

Prices are in USD, pay-as-you-go, excluding taxes and discounts, and are read
from the public Azure Retail Prices API. The estimate is not a quote or a
full-footprint forecast. Network or pricing ambiguity is reported as
`UNKNOWN`; the CLI does not substitute a cached or fabricated price.

## Staged infrastructure provisioning

The PostgreSQL server must support password authentication because both
pinned applications require password-based PostgreSQL DSNs. Entra
authentication remains enabled for the bootstrap administrator. The initial
Bicep deployment intentionally omits PostgreSQL so its Key Vault exists
before the administrator secret is created.

Create/select the azd environment and explicitly set its application region,
stable AKS version, and PostgreSQL version/SKU/tier. The PostgreSQL settings
remain required in phase 1 even though that server is deferred; there are no
silent SKU or region defaults. Then set the initial phase and empty secure
parameter:

```bash
azd env new <environment-name>
azd env set AZURE_LOCATION <selected-region>
azd env set AKS_KUBERNETES_VERSION <supported-version>
azd env set POSTGRES_VERSION <supported-major>
azd env set POSTGRES_SKU_NAME <selected-sku>
azd env set POSTGRES_SKU_TIER <selected-tier>
azd env set PROVISION_POSTGRES false
azd env set POSTGRES_ADMIN_PASSWORD ""
azd provision
```

Run `doctor --check-azure` with the same explicit values before provisioning.
Regional service support, permissions, quotas, and availability must be
reviewed; read-only checks do not register providers or guarantee capacity.

After Key Vault is ready, create the administrator secret through azd's
interactive secure-secret flow. Enter a high-entropy value from an approved
password manager; do not put it in a command argument or shell variable:

```bash
azd env set-secret POSTGRES_ADMIN_PASSWORD
azd env set PROVISION_POSTGRES true
azd provision
```

The azd environment stores a Key Vault reference, not the password. Bicep
receives it only as a secure parameter. PostgreSQL application/migration roles,
Kubernetes workloads, and their runtime secrets are not yet provisioned.

## Initial EthelApp administrator

The pinned App bootstrap script uses the fixed internal login name
`ethelapp_admin`; there is no default password. With the plan's default
`ETHEL_AUTH_MODE=internal`, the operator chooses a password, enters it through
the secure Key Vault secret flow, and keeps it in an approved password manager.
After Key Vault is provisioned, the operator can enter it without echo using
`azd env set-secret ETHELAPP_ADMIN_PASSWORD`. The planned bootstrap Job reads
it from a mounted secret file and never emits it; the user signs in as
`ethelapp_admin` with the password they chose. The pinned script preserves an
existing password on rerun unless an operator explicitly requests a reset.
This internal-password path is for dev/test, not production. EthelApp enforces
its eight-character minimum during bootstrap; azEthel will not add a duplicate
password-policy check.

If an installation explicitly uses `ETHEL_AUTH_MODE=oidc`, there is no internal
password to deliver: the intended user signs in through the configured
identity provider and an operator must explicitly promote that existing
account. Automatic first-user promotion is not supported. These bootstrap
workloads are not implemented yet; do not treat this as an available login
workflow until deployment readiness is complete.

`azure.yaml` is infrastructure-only. There is no `azethel up`, application
build/deploy hook, or successful app smoke test yet. See the plan for the
remaining gates, including the synchronous chat timeout risk. The old
`bin/azethel` is not the supported entry point.

Readiness collection is shared separately from CLI reporting so a future
deployment entry point can reuse it. A Deploy to Azure button would still need
to orchestrate the staged secret setup, builds, and Kubernetes rollout; it is
not implemented.
