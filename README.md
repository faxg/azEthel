# azEthel

azEthel is a standalone AKS demonstrator for EthelApp and EthelFlow. The
[deployment plan](.azure/deployment-plan.md) and
[ETHEL alignment log](.azure/ethel-alignment.md) describe the target. No Azure
deployment has been run.

See the [current checkpoint](.azure/deployment-plan.md#current-implementation-and-codespaces-handoff)
for what to resume next.

The Gum-powered shell CLI, azd/Bicep foundation, source-ref checks, read-only Azure
preflight, and Kustomize namespace/static app-node pool exist. Application
workloads, Foundry deployment, and bootstrap are not ready: the ETHEL-owned
model/derivation configuration, database role/bootstrap contract, public
hostname/TLS inputs, and measured per-process resource settings are unresolved.
Do not apply the Kustomize overlay yet; its static `Standard_D8as_v5` node pool
can incur charges.

## Codespaces and Dev Containers (recommended)

[Open in GitHub Codespaces](https://codespaces.new/faxg/azEthel?quickstart=1)
and wait for the image build and automatic setup to finish. Access to this private repository
and permission to use Codespaces are required.

Locally, install a Linux container runtime and the
[VS Code Dev Containers extension](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.remote-containers),
then run **Dev Containers: Clone Repository in Container Volume** with this
repository's URL, or **Dev Containers: Reopen in Container** from an existing
checkout. On Windows, prefer a container-volume checkout over a OneDrive or
Windows bind mount.

The [container configuration](.devcontainer/devcontainer.json) uses Microsoft's
digest-pinned general-purpose Bookworm Dev Container image, with Git and Bash.
Exact-version Dev Container Features add Azure CLI 2.94.0,
Bicep 0.49.2, Azure Developer CLI 1.40.1, and kubectl 1.36.7 (including
Kustomize). Helm and Minikube are disabled. No Docker-in-Docker or host Docker socket is needed.
The [Dockerfile](.devcontainer/Dockerfile) adds Azure kubelogin 0.2.22 and
[Gum](https://github.com/charmbracelet/gum) 2.0.2 with verified amd64/arm64
checksums, plus jq, curl, GNU coreutils, ShellCheck, and Bats-core.
Feature installers are maintained upstream.

Features run after the Dockerfile build. The
[post-create setup](.devcontainer/setup.sh) then runs automatically as `vscode`,
checks the composed shell application with ShellCheck, runs the Bats regression
and real-Gum terminal tests, and smoke-tests CLI help and version output.
There is no application build or language-worker installation. VS Code waits for this step
before attaching; errors fail setup rather than reporting a ready environment.
No manual setup commands or activation are needed.

azEthel has no Go or Python application dependency. Azure CLI may include its
own Python runtime; that is managed by its installer, not azEthel.

The first build and automatic setup require internet access and may take
several minutes. For an existing Codespace or Dev Container, run **Codespaces:
Rebuild Container** or **Dev Containers: Rebuild Container**; setup runs
automatically afterward. Changing the configuration does not update a running
container. A fresh image build and complete rebuilt-container acceptance gate
remain unverified. Codespaces prebuilds can amortize image creation without
adding unrelated tools.

GitHub Copilot and Copilot Chat are declared for automatic editor extension
installation in new Codespaces and Dev Containers. Sign in with an entitled
GitHub account if prompted; organization policies apply. No credentials or
conversation history are baked into the image. For the verified checkpoint,
remaining gates, and a fresh-chat prompt, follow the
[Codespaces handoff](.azure/deployment-plan.md#current-implementation-and-codespaces-handoff).

Once the workspace is ready, use the repository launcher:

```bash
./azethel --help
./azethel az login --use-device-code
./azethel az account set --subscription "<subscription-name-or-id>"
./azethel az account show --output table
./azethel azd auth login --use-device-code
```

Azure CLI and azd authenticate separately. Use your organization's approved
sign-in flow; if device-code login is blocked, use the tools' browser login
instead. Review the active subscription and tenant before configuring the
azd environment in [staged infrastructure provisioning](#staged-infrastructure-provisioning).

The root `azethel` script owns command flow and uses Gum for terminal UX:
branding, menus, Markdown rendering, tables, and animated progress.
Sourced Bash command handlers compose existing tools directly; jq validates
structured responses, builds reports, and calculates approximate prices.
There is no private worker, custom terminal framework, or build step.
Shell edits take effect immediately. Reports need Bash, jq, and GNU timeout;
terminal styling and menus also need Gum. Estimates need curl and source
verification needs Git. Missing Azure/Kubernetes tools are readiness results,
not an excuse to claim deployment readiness.
Rebuild the container after changing tool versions. The restricted Docker build context contains only the
Dockerfile, not application sources, local credentials, Git history, or host
environments. Setup tests the mounted checkout.

The maintained project layout is:

| Path | Purpose |
|---|---|
| [`azethel`](azethel), [`scripts/`](scripts/) | Bash/Gum commands, completion, and jq report rendering |
| [`scripts/commands/`](scripts/commands/), [`scripts/filters/`](scripts/filters/) | Readiness, refs, and estimates with pure jq response checks |
| [`tests/`](tests/) | Bats fixtures, CLI/source/pricing checks, and real-Gum terminal tests |
| [`.devcontainer/`](.devcontainer/) | Tool installation and checkout setup |
| [`config/`](config/) | Shared regional policy and authoritative source pins/build contracts |
| [`azure.yaml`](azure.yaml), [`infra/`](infra/), [`k8s/`](k8s/) | azd entry point, Bicep modules, and Kustomize manifests |
| [`.azure/`](.azure/) | Tracked architecture documents and ignored local azd environment state |

There are no project runtime build artifacts. Local azd environment files are not
disposable build artifacts; preserve them and keep them out of source control.

Startup never signs in, registers providers, provisions Azure resources,
or applies Kubernetes manifests. No host Docker socket or Azure/Kubernetes
credential directories are mounted. Sign in explicitly inside each new
container; sign-in state is not guaranteed to survive rebuilding. Codespaces
and later Azure deployments may incur charges.

**Tooling-ready is not deployment-ready:** the application workloads and
other deployment gates described above remain unfinished. `./azethel diagnose`
still reports those blockers; do not provision or apply the overlay yet.
The following optional local acceptance checks validate a rebuilt container
after automatic setup; they are not required setup steps. No Azure sign-in
is required:

```bash
bash tests/run.sh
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

Every command must exit zero; Azure CLI version output must be valid JSON.
Successful compilation and rendering do not authorize provisioning or applying
the overlay.

## CLI setup without a container

Install Bash 4.4+, [Gum 2.0.2](https://github.com/charmbracelet/gum#installation),
[jq 1.6+](https://jqlang.org/download/), GNU coreutils (`timeout`), curl, and Git.
Azure tools are needed for their corresponding readiness checks or passthrough,
not to display help. Development tests additionally need ShellCheck, Bats-core 1.5+,
and the util-linux `script` PTY helper. From the checkout root:

```bash
./azethel --help
./azethel menu
bash tests/run.sh
```

Help and completion do not need the reporting tools; raw Azure passthrough
needs only the selected native tool. Nothing compiles or downloads on launch.
Keep the checkout available for the sourced modules and project/policy checks.
Windows/Git Bash requires equivalent GNU utilities; its full acceptance, as
well as ARM64 and hosted Codespaces acceptance, remains unverified.

### Start here

From the checkout root:

```bash
./azethel --help
./azethel diagnose
./azethel diagnose --check-refs
./azethel menu
```

Start with `diagnose` to see tool and readiness checks; add `--check-refs` to
verify the pinned App and Flow source refs over Git. Neither command signs in
or changes Azure resources. `diagnose` never looks up prices; run
`./azethel estimate` explicitly for approximate public retail prices.
No Azure subscription is needed for
these first checks.

The read-only `diagnose` and `estimate` commands use these initial defaults:

| Setting | Default |
|---|---|
| Application and AI regions | `westeurope` |
| AKS Kubernetes version | `1.36` |
| PostgreSQL version | `16` |
| PostgreSQL SKU / tier | `Standard_D2s_v3` / `GeneralPurpose` |
| AI mode | `managed` |

These are demonstrator starting points, **not verified availability or sizing**.
Options override environment values, which override defaults; output labels the
source of each value. The commands do not save defaults to the azd environment.
`managed` describes the intended AI mode; Foundry provisioning and compatible
models are not implemented or verified. Check versions, quotas, model
availability, and regional support before deployment.

Results are summarized as **PASS** (checked), **FAIL** (needs attention), or
**UNKNOWN** (not verified). Terminal `diagnose` output folds passing checks
into one count and lists FAIL and UNKNOWN checks with their details in a compact
table; JSON retains every check. `diagnose` exits nonzero if any check is FAIL
or UNKNOWN. In this unfinished project, missing workloads and unverified
deployment inputs are expected; do not provision or apply the overlay.
Follow the displayed next steps and use `./azethel diagnose --help` for options.

For the full local tool check, install [Git](https://git-scm.com/install/),
[Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) 2.86.0 or
later with [Bicep](https://learn.microsoft.com/azure/azure-resource-manager/bicep/install),
[Azure Developer CLI](https://aka.ms/install-azd),
[kubectl](https://kubernetes.io/docs/tasks/tools/), and
[kubelogin](https://azure.github.io/kubelogin/install.html).
You can run `diagnose` before installing them; its results identify missing
tools. The links above provide installation instructions.

For source checks alone, use
`./azethel refs`; pass `--app-ref`
and `--flow-ref` to select other branches, tags or full commit SHAs.
The checks fetch into temporary Git repositories and verify required
build/bootstrap files and documented build/process markers. They verify
source layout, not image build success or runtime compatibility.

### One CLI for azEthel and Azure tools

Interactive commands display an ASCII logo and use Gum's styled Markdown,
readiness summary tables, and animated spinners around real work. There are no
artificial splash-screen delays or handwritten animation loops.
Running `./azethel` without arguments always shows help. Use `./azethel menu`
or its alias `./azethel ui` to open the Gum menu explicitly, with a region input
for estimates. The menu exposes only existing read-only operations; it never
signs in or starts deployments. The ASCII logo appears once, with the subtitle
`Ethel on Azure / command line tools`; there are no additional taglines.
Redirected output stays plain, with no animation, color, or runtime logo.
`NO_COLOR` or `--no-color` disables color; `--no-progress` disables animation;
`TERM=dumb` selects plain output. Report commands remain noninteractive.

For automation, reports support `--output json` (or `-o json`) without Gum.
JSON stdout contains exactly one report with `command`, `ready`, `settings`
(including each value's source), `checks`, optional `cost`, and `next_steps`.
Secrets and subscription/tenant IDs are not included. `estimate` is informational:
it exits zero even when individual prices or the total remain UNKNOWN; `ready`
is always false and `cost.approximate` is true for estimates.
`diagnose` and `refs` exit 1 for FAIL or UNKNOWN,
usage errors exit 2, and interrupted commands exit 130.

```bash
./azethel diagnose --output json
./azethel estimate --output json
./azethel version
./azethel --version
source <(./azethel completion bash)
```

Completion scripts are also available for `zsh`, `fish`, and `powershell`.
Completions suggest command and option names; they do not query Azure.
Version JSON contains `version`, `os`, `arch`, and `ux`; the former Go runtime
metadata has been removed. See the [refactoring change log](.azure/deployment-plan.md#cli-refactoring-change-log)
for deliberate behavior and test changes.
Put `az` or `azd` immediately after `azethel`; all following flags belong to
that tool, not azEthel.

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
operations as their native counterparts, without running `diagnose` first.
The deployment gates and two-phase secret setup below still apply; application
deployment is not ready.

For optional, read-only subscription checks, use the displayed defaults or
override any settings:

```bash
./azethel diagnose --check-refs --check-azure \
  --location westeurope --ai-location westeurope \
  --kubernetes-version 1.36 --postgres-version 16 \
  --postgres-sku-name Standard_D2s_v3 --postgres-sku-tier GeneralPurpose \
  --ai-mode managed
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
features. Options passed to `diagnose` do not configure `azd`.

Pricing is exclusively an explicit, read-only `./azethel estimate` operation;
it uses the displayed
environment values or defaults unless options override them. It prices
one Linux `Standard_D8as_v5` app node and includes currently matchable AKS
Automatic charges, ACR Basic, 50 GB of Hot LRS Blob data, 5 GB of monthly Log
Analytics ingestion, and 128 GB of PostgreSQL storage. PostgreSQL compute is
based on the displayed PostgreSQL SKU and tier. It reports a partial subtotal only
for items whose current retail prices are unambiguous. The total remains
`UNKNOWN`: Gateway/load balancer/public IP, networking, extra or surge nodes,
excess backup, Key Vault operations, ACR build/image usage beyond Basic
allowances, and AI model deployment and usage are not included. Assumptions
include 730 hours per month, no customer charge for AKS Automatic system nodes,
and sufficient PostgreSQL backup allowance.

Prices are in USD, pay-as-you-go, excluding taxes and discounts, and are read
from the public Azure Retail Prices API. The estimate is not a quote or a
full-footprint forecast. Calculations use jq floating-point arithmetic and
rounded display amounts, not the former exact-decimal worker: results are
approximate, not billing-accurate. Display amounts round to the nearest cent;
the subtotal rounds the sum of unrounded supported amounts.
PostgreSQL compute supports D-series/GeneralPurpose and
E-series/MemoryOptimized mappings only; unsupported or mismatched selections
stay UNKNOWN.

Pricing has one shared 120-second budget, bounded HTTPS requests, at most
20 pages per lookup, five-hop redirect chains, and 8 MiB of response bodies
per lookup. Redirects and pagination must remain on `prices.azure.com`.
Deadline exhaustion returns an explicit all-UNKNOWN estimate, without a subtotal.
Network or pricing ambiguity is reported as
`UNKNOWN`; the CLI does not substitute a cached or fabricated price.

## Staged infrastructure provisioning

The PostgreSQL server must support password authentication because both
pinned applications require password-based PostgreSQL DSNs. Entra
authentication remains enabled for the bootstrap administrator. The initial
Bicep deployment intentionally omits PostgreSQL so its Key Vault exists
before the administrator secret is created.

Create/select the azd environment and set its application region, AKS version,
and PostgreSQL version/SKU/tier. The following values match the read-only CLI
defaults; replace them if validation requires different values. They must be
set in `azd` explicitly because the parameter file does not use the CLI's
fallbacks. PostgreSQL settings remain required in phase 1 even though that
server is deferred. Then set the initial phase and empty secure parameter:

```bash
azd env new <environment-name>
azd env set AZURE_LOCATION westeurope
azd env set AKS_KUBERNETES_VERSION 1.36
azd env set POSTGRES_VERSION 16
azd env set POSTGRES_SKU_NAME Standard_D2s_v3
azd env set POSTGRES_SKU_TIER GeneralPurpose
azd env set PROVISION_POSTGRES false
azd env set POSTGRES_ADMIN_PASSWORD ""
azd provision
```

Run `diagnose --check-azure` with the same explicit values before provisioning.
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
remaining gates, including the synchronous chat timeout risk.

Readiness collection is shared separately from Gum presentation so a future
deployment entry point can reuse it. A Deploy to Azure button would still need
to orchestrate the staged secret setup, builds, and Kubernetes rollout; it is
not implemented.
