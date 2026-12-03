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
checks the composed shell application with ShellCheck, runs the fast Bats
regression suite including real-Gum terminal coverage, and smoke-tests CLI help
and version output. Additional slower cases run only when explicitly selected.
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
./azethel menu
```

In the menu, **Sign in to Azure** offers **Both tools (recommended)** or either
tool separately, browser or device-code login, and an optional tenant
ID/domain. Sign in to both tools with the same account. Then use **Select Azure
targets** (also offered after login):

1. Select an enabled subscription from Azure CLI's discovered subscriptions.
   The tenant is taken from that subscription; it need not be copied manually.
2. Select an existing resource group, or create one. The suggested name is
   `rg-azethel` and the suggested region is `westeurope` (or `AZURE_LOCATION`
   if set); both can be changed. The region must be in the EU policy.
3. Select an azd environment or create one (default name `dev`, location
   `westeurope`, or `AZURE_LOCATION` if set).
4. Confirm the displayed targets. If you chose a new resource group, the CLI
   creates it only after confirmation. It then sets the active Azure CLI
   subscription and persists `AZURE_SUBSCRIPTION_ID`, `AZURE_TENANT_ID`, and
   `AZURE_RESOURCE_GROUP` in the selected azd environment for later runs.
5. Use **Select locations** to choose application and AI regions from the EU
   policy list. Saved choices are suggested on your next visit; initial choices
   default to `westeurope`. Confirm to save `AZURE_LOCATION` and
   `AZURE_AI_LOCATION` to the selected azd environment. No Azure resource is
   changed. The AI region is reserved for future configuration; AI deployment
   and regional model availability are not implemented or verified.
6. Run **Check readiness**. This verifies authentication and identity alignment
   separately; selecting targets does not grant access or log either tool in.

Subscription discovery uses the cached Azure CLI login, not azd's separate
login. Apart from an explicitly confirmed new resource group, no Azure
resources are created by this flow. Existing azd targets are replaced only
after confirmation; failures can leave partial local selections or a newly
created resource group, which is not deleted automatically. The CLI reports
failures so you can retry and select that group.
The azd environment is always configured in this checkout, even when the
launcher is invoked from another directory.
The resource group's location is selected when it is created and cannot be
changed by saving application or AI regions. For estimates, leave the region
prompt blank to use the saved application region. Environment variables and
explicit command options still override saved values.

The equivalent native commands remain available:

```bash
./azethel az login --use-device-code
./azethel az account set --subscription "<subscription-name-or-id>"
./azethel az account show --output table
./azethel azd auth login --use-device-code
```

Azure CLI and azd authenticate separately; sign in with the same account and
tenant. In a Dev Container or Codespace, browser login may stall waiting for
the callback. Cancel with Ctrl+C and use `azd auth login --use-device-code`,
then open the displayed URL in your browser and enter the code; do not share
it. Use your organization's approved sign-in flow. If device-code login is
blocked, use browser login instead. Review the active subscription and tenant
before configuring the azd environment in
[infrastructure provisioning](#infrastructure-provisioning).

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
or applies Kubernetes manifests. No host Docker socket or host credential
directories are mounted. Codespaces and later Azure deployments may incur
charges.

### Login persistence

The UI and raw passthrough use the same native tools and user configuration:
Azure CLI stores state under `~/.azure`; azd stores its separate login under
`~/.azd`. Opening another terminal or starting another CLI session reuses these
caches; the CLI does not log out, change `HOME`, or put credentials in the
checkout. azd deployment targets are separate, ignored project state under
`.azure/` and are preserved with the checkout.

The Dev Container mounts each native cache in its own named Docker volume,
scoped by `${devcontainerId}`, with private `vscode`-owned directories. This
keeps caches across restarts and ordinary local container rebuilds while those
volumes are retained, without importing host logins or sharing a single
repository-wide credential volume. Rebuild once to apply this configuration
and sign in again if needed; existing container caches are not copied.
Volume pruning, a new/deleted Codespace, or a full Codespaces rebuild may
remove these caches. Container lifecycle persistence still needs a manual
rebuilt-container test; it cannot guarantee permanent authentication.

Token expiration, revocation, MFA and tenant policies can still require
reauthentication. Use `./azethel az logout` and
`./azethel azd auth logout` to clear the respective native logins. Treat cache
volumes as sensitive and do not share or commit them. Explicit
`AZURE_CONFIG_DIR` / `AZD_CONFIG_DIR` overrides are honored unchanged; if you
use them, provide persistence for those paths yourself.

### Local acceptance checks

**Tooling-ready is not deployment-ready:** the application workloads and
other deployment gates described above remain unfinished. A green
`./azethel diagnose` is infrastructure preflight, not proof of a working app;
do not apply the placeholder overlay as an application deployment.
The following optional local acceptance checks validate a rebuilt container
after automatic setup; they are not required setup steps. No Azure sign-in
is required:

```bash
bash tests/run.sh --all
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

The default test run checks Bash syntax, runs ShellCheck, and exercises fast
CLI tests. Codespaces post-create setup uses this same fast path. To narrow
your feedback loop or opt into slower cases:

```bash
bash tests/run.sh tests/diagnose.bats             # fast diagnose checks
bash tests/run.sh --heavy tests/pricing.bats      # when changing heavy pricing behavior
bash tests/run.sh --all                          # explicit full validation / merge gate
```

For ordinary coding tasks, stop once the relevant fast checks and any affected
heavy checks pass. A full-suite run is not a routine final step: reserve it for
explicitly requested full validation or a dedicated merge/release gate.
Documentation-only changes do not need a test run.

See [AGENTS.md](AGENTS.md) for the coding-agent workflow.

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
./azethel menu
```

`diagnose` checks local tools and settings first, then verifies configured
source refs, Azure authentication, the selected subscription and existing
resource group, minimum node quota, regional SKUs and an ARM what-if preview.
It does not sign in, modify the azd environment, provision resources, or look
up prices. It requires network access and a selected, authenticated Azure
target for a complete result; local failures skip the online checks.
Run `./azethel estimate` separately for approximate public retail prices.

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
table. FAIL is red, UNKNOWN amber, and PASS green unless color is disabled.
The footer lists concrete remediation steps and commands (replace any
`<...>` placeholders) followed by clickable help links in supporting terminals;
redirected output prints the URLs. JSON retains every check and includes
`remediation` with `owner`, `action`, and `url` for non-passing checks; some
also include `commands`.
`diagnose` exits nonzero if any check is FAIL
or UNKNOWN. A green result means the **preflight checks** passed, not that
the application is implemented or that deployment, permissions outside the
preview, service capacity or quota are guaranteed.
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
for estimates. The menu returns after each check and offers explicit Azure CLI
and azd sign-in actions with device-code or browser authentication, optional
tenant selection, and a confirmed subscription/resource-group/azd-environment
picker. Sign-in and target selection change local tool state; target selection
can also create a resource group after confirmation. They do not start
deployments.
Other Azure operations remain available through raw passthrough commands.
The ASCII logo appears once, with the subtitle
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
The deployment gates and infrastructure setup below still apply; application
deployment is not ready.

For read-only preflight, use the displayed defaults or override settings:

```bash
./azethel diagnose \
  --location westeurope \
  --kubernetes-version 1.36 --postgres-version 16 \
  --postgres-sku-name Standard_D2s_v3 --postgres-sku-tier GeneralPurpose
```

Replace the example selections with values that have been verified for your
subscription and workload. The checks compare the active Azure CLI subscription
and tenant with the selected azd environment's configured targets. Missing
targets are reported as `UNKNOWN`, mismatches as `FAIL`, and IDs are never
printed; the check does not switch either context. The Azure CLI and azd
management tokens are compared locally for the same principal and tenant;
neither token is printed or stored in the azd environment. Read-only ARM
what-if checks the resource-group template with provider validation and a
temporary placeholder instead of the real PostgreSQL secret. It does not
execute azd hooks or verify Key Vault data-plane access. An absent resource
group, failed/incomplete preview or missing prerequisites prevents a green
result. What-if and the eight-vCPU minimum do not guarantee live allocation,
system/surge capacity, all quotas, future Key Vault access or app readiness.
The managed-domain preview check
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

## Infrastructure provisioning

The PostgreSQL server must support password authentication because both
pinned applications require password-based PostgreSQL DSNs. Entra
authentication remains enabled for the bootstrap administrator.
Bicep dependency ordering is handled internally by `./azethel provision`:
create shared infrastructure when needed, securely generate/store the
administrator secret, then provision PostgreSQL. There are no manual phase
switches or password prompts.

Create/select an azd environment, sign in, and select matching subscription and
tenant targets. Review live checks before creating billable resources:

```bash
azd env new <environment-name>
az login
azd auth login
azd env set AZURE_SUBSCRIPTION_ID <subscription-id>
azd env set AZURE_TENANT_ID <tenant-id>
azd env set AZURE_RESOURCE_GROUP <existing-resource-group>
./azethel diagnose
./azethel provision
```

If `azd auth login` stalls in a Dev Container or Codespace, see the
[device-code login instructions](#codespaces-and-dev-containers-recommended).

`provision` prompts for confirmation in an interactive terminal; use `--yes`
for an explicitly approved noninteractive run. It is **infrastructure-only**,
not an application deployment, and does not automatically invoke `diagnose`.
Review the preflight and its limitations before provisioning.

Defaults match `diagnose`: `westeurope`, AKS `1.36`, PostgreSQL `16`,
`Standard_D2s_v3` / `GeneralPurpose`. Options override environment settings,
which override defaults. Unlike read-only commands, `provision` persists
effective infrastructure settings to the selected azd environment.
PostgreSQL is enabled by default; omit it explicitly or override sizing:

```bash
./azethel provision --yes --skip-postgres
./azethel provision --yes --location northeurope \
  --postgres-sku-name Standard_D4s_v3 --postgres-sku-tier GeneralPurpose
```

`--skip-postgres` does not delete an existing server or overwrite its saved
settings or secret reference. Core-only previews and provisioning use
temporary PostgreSQL parameter defaults without checking its SKU. Raw `azd`
passthrough remains unchanged for advanced lifecycle operations;
`PROVISION_POSTGRES` is an internal Bicep switch, not an operator-managed
deployment phase.

The provisioning identity needs resource/role-assignment permissions plus
Key Vault secret list/get/set access (for example **Key Vault Secrets Officer**
at the vault scope). If vault access is denied after core provisioning, the
command stops without creating/replacing a secret and explains the required
role; grant access and rerun. It does not silently assign privileges.
Azure CLI, azd, an installed Bicep CLI, and OpenSSL are required.

The password is generated in a private temporary file, sent to Key Vault
without putting it in arguments, environment variables, or logs, and removed
after storage. Reruns reuse the azd Key Vault reference; if saving that reference
failed, they reuse the existing `postgres-admin-password` secret instead of
rotating it. Disabled secrets or failed metadata queries stop provisioning.
Do not run multiple provisioning processes against the same environment
concurrently.
The azd environment stores only a reference, and Bicep receives a secure
parameter. PostgreSQL application/migration roles, Kubernetes workloads, and
their runtime secrets are not yet provisioned.

### Work remaining for application deployment

1. **Operator:** run `diagnose`; fix tool versions,
   source access, context alignment, provider registrations and regional quotas.
2. **Operator + project:** select compatible embedding/reasoning models and
   configure their endpoints and credentials; verify actual model calls.
3. **Project:** implement clean source-image builds and immutable digests,
   database roles/grants, migrations and idempotent application bootstrap.
4. **Project:** replace placeholder manifests with Flow/App workloads, probes,
   Services and NetworkPolicies; add Gateway/HTTPRoute and HTTPS certificate
   wiring, then verify rollout readiness.
5. **Project + operator:** run dependency, public HTTPS and authenticated
   end-to-end smoke tests before claiming the installation is ready.

These are real implementation gaps, not settings that `provision` can
automatically repair. The diagnostic footer links to relevant documentation.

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
