# azEthel

azEthel is a standalone AKS demonstrator for EthelApp and EthelFlow. The
[deployment plan](.azure/deployment-plan.md) and
[ETHEL alignment log](.azure/ethel-alignment.md) describe the target.
Infrastructure creation and read-only deployed-resource checks were verified
on 2026-12-15. Application deployment and teardown/recreation remain unverified.

See the [workload deployment plan](docs/workload-deployment-plan.md) for the
current review, concrete blockers and next implementation steps.

The [Foundry deployment plan](docs/foundry-deployment-plan.md) documents the
implemented account, project, model, private-network and Key Vault integration.
The account, project, both model deployments and approved private endpoint now
exist in the reviewed environment. Model/API compatibility and in-cluster
calls remain unverified.

The Gum-powered shell CLI, Bubble Tea terminal UI, azd/Bicep foundation,
source-ref checks, read-only Azure preflight, and Kustomize namespace/static
app-node pool and Foundry provisioning are implemented. The workload CLI has
a staged rollout path, but the reviewed Azure target still needs one-time
setup, and no live workload deployment, capacity measurement, or browser
acceptance has passed yet. Use the confirmed workload CLI rather than applying
the Kustomize overlay directly; its app node can incur charges. The default node SKU is restricted in Switzerland North
for the tested subscription. Verify SKU availability and quota, as well as
workload sizing, before deploying.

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
Exact-version Dev Container Features add Go 1.27.4, Azure CLI 2.94.0,
Bicep 0.49.2, Azure Developer CLI 1.40.1, and kubectl 1.36.7 (including
Kustomize). Helm and Minikube are disabled. No Docker-in-Docker or host Docker socket is needed.
The [Dockerfile](.devcontainer/Dockerfile) adds Azure kubelogin 0.2.22 and
[Gum](https://github.com/charmbracelet/gum) 2.0.2 with verified amd64/arm64
checksums, plus jq, curl, GNU coreutils, ShellCheck, and Bats-core.
Feature installers are maintained upstream.

Features run after the Dockerfile build. The
[post-create setup](.devcontainer/setup.sh) then runs automatically as `vscode`,
checks the composed shell application with ShellCheck, runs the fast Bats
regression suite including real-terminal coverage, builds/tests the Bubble Tea
UI, and smoke-tests CLI help and version output. Additional slower cases run
only when explicitly selected.
There is no application build or language-worker installation. VS Code waits for this step
before attaching; errors fail setup rather than reporting a ready environment.
No manual setup commands or activation are needed.

Go 1.26+ is needed to build/develop the terminal UI, not to run the shell CLI
or an already-built UI. Azure CLI may include its own Python runtime; that is
managed by its installer, not azEthel.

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

The full-screen UI keeps the selected azd environment, resource group,
application region and AI region visible above **Guided setup** and individual
tasks. It refreshes them after sign-in or target/location changes; a failed
refresh is shown instead of stale values. Use the arrow
keys and Enter, Esc to cancel a step or return home, and **Save & exit** or `q`
to quit when idle. Confirmed targets and locations are saved during their
respective steps; exiting does not save unconfirmed input.
Results stay visible until Enter; use Up/Down or Page Up/Down to scroll and
`r` to retry. Completed steps are tracked for this session, not persisted as
claims about Azure readiness. The renderer updates changed cells instead of
clearing/reprinting the entire terminal. `--no-progress` disables animation;
`--no-color` or `NO_COLOR` disables color.

The full-screen UI shows a vertical timeline of provisioning validation,
settings, dependencies, secret preparation, deployment and verification. It displays
completed, current, skipped and failed/interrupted steps together, with an
animated active indicator and current operation. Interactive CLI commands use
the same spinner style for the current operation; `--verbose` adds task details.
Redirected output defaults to results, warnings and errors.
`--no-progress` disables animation and `--no-color` uses plain styling. The
timeline reflects actual phases, not per-resource Azure deployment progress;
cancellation may leave Azure changes. The interactive banner links to the
generic Azure Dashboard, not a specific deployment or live log stream.

**First manual test:** run `./azethel ui`, open **Guided setup**, then try
sign-in, target/environment selection, locations and readiness. Native sign-in
temporarily takes over the terminal and returns to the UI; device codes are
not retained in its log. Try cancelling a form and a running check, then retry.
Cost estimation and infrastructure provisioning are optional. Provisioning is
blocked until readiness passes in this session and you explicitly confirm
billable creation; selecting it alone never provisions. Cancellation does not
roll back completed Azure operations. **Validate deployed infrastructure** checks
resource existence/provisioning state. **Deprovision infrastructure** is available
only from Home, not Guided setup; it requires typing the selected resource group
name and deletes that entire group, including unrelated resources/data.
Application deployment remains unavailable.

In the UI, **Sign in to Azure** offers **Both tools (recommended)** or either
tool separately, browser or device-code login, and an optional tenant
ID/domain. Sign in to both tools with the same account. Then use **Select Azure
targets** (the next step in Guided setup):

1. Select an enabled subscription from Azure CLI's discovered subscriptions.
   The tenant is taken from that subscription; it need not be copied manually.
2. Select an existing resource group, or create one. The suggested name is
   `rg-azethel` and the suggested region is `swedencentral` (or `AZURE_LOCATION`
   if set); both can be changed. The region must be in the EU policy.
3. Select an azd environment or create one (default name `dev`, location
   `swedencentral`, or `AZURE_LOCATION` if set).
4. Confirm the displayed targets. If you chose a new resource group, the CLI
   creates it only after confirmation. It then sets the active Azure CLI
   subscription and persists `AZURE_SUBSCRIPTION_ID`, `AZURE_TENANT_ID`, and
   `AZURE_RESOURCE_GROUP` in the selected azd environment for later runs.
5. Use **Select locations** to choose application and AI regions from the EU
   policy list. Saved choices are suggested on your next visit; initial choices
   default to `swedencentral` for both application and AI independently.
   Confirm to save `AZURE_LOCATION` and
   `AZURE_AI_LOCATION` to the selected azd environment. No Azure resource is
   changed. The AI region configures Foundry provisioning; model availability,
   quota and compatibility are not checked by this selection flow.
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
changed by saving application or AI regions. UI estimates use the saved/default
application region. Environment variables and
explicit command options still override saved sizing and location values.
Saved azd targets take precedence over shell target variables.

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

The root `azethel` script owns command flow and uses Gum for CLI presentation:
branding, Markdown rendering, tables, and animated progress.
Sourced Bash command handlers compose existing tools directly; jq validates
structured responses, builds reports, and calculates approximate prices.
The separate Go/Bubble Tea UI handles full-screen navigation and forms. It calls
the same shell commands and setup helpers, using a private local Unix socket
for prompts; it does not duplicate Azure operations or pricing logic.
Shell edits take effect immediately; UI edits require an explicit rebuild.
Reports need Bash, jq, and GNU timeout; styled CLI output needs Gum, but the
full-screen UI itself does not. Estimates need curl and source verification
needs Git. Missing Azure/Kubernetes tools are readiness results,
not an excuse to claim deployment readiness.
Rebuild the container after changing tool versions. The restricted Docker build context contains only the
Dockerfile, not application sources, local credentials, Git history, or host
environments. Setup tests the mounted checkout.

The maintained project layout is:

| Path | Purpose |
|---|---|
| [`azethel`](azethel), [`scripts/`](scripts/) | Bash/Gum commands, completion, and jq report rendering |
| [`cmd/azethel-ui/`](cmd/azethel-ui/), [`go.mod`](go.mod) | Bubble Tea UI, local prompt bridge, and focused Go tests |
| [`scripts/commands/`](scripts/commands/), [`scripts/filters/`](scripts/filters/) | Readiness, refs, and estimates with pure jq response checks |
| [`tests/`](tests/) | Bats fixtures, CLI/source/pricing checks, and real-Gum terminal tests |
| [`.devcontainer/`](.devcontainer/) | Tool installation and checkout setup |
| [`config/`](config/) | Shared regional policy and authoritative source pins/build contracts |
| [`azure.yaml`](azure.yaml), [`infra/`](infra/), [`k8s/`](k8s/) | azd entry point, Bicep modules, and Kustomize manifests |
| [`.azure/`](.azure/) | Tracked architecture documents and ignored local azd environment state |

The ignored `.build/azethel-ui` binary is built explicitly; no compilation or
download happens on launch. Local azd environment files are not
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
and the util-linux `script` PTY helper. Building/testing the UI also requires
[Go 1.26+](https://go.dev/dl/). From the checkout root:

```bash
./azethel --help
bash scripts/build-tui.sh
./azethel menu
bash tests/run.sh
```

The default test run checks Bash syntax, runs ShellCheck, and exercises fast
CLI tests. Codespaces post-create setup uses this same fast path. To narrow
your feedback loop or opt into slower cases:

```bash
bash tests/run.sh tests/diagnose.bats             # fast diagnose checks
bash tests/run.sh tests/terminal.bats             # Go UI tests/build + fast terminal checks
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
./azethel version
./azethel menu
```

For the complete shell workflow, see the [CLI walkthrough](#cli-walkthrough).

`diagnose` checks local tools and settings first, then verifies configured
source refs, Azure authentication, the selected subscription and existing
resource group, minimum node quota, regional SKUs and an ARM what-if preview.
It does not sign in, modify the azd environment, provision resources, or look
up prices. It requires network access and a selected, authenticated Azure
target for a complete result; local failures skip the online checks.
Run `./azethel estimate` separately for approximate public retail prices.

### Shared configuration

Edit [config/settings.json](config/settings.json) for repository-wide defaults
and platform sizing. It is the single source consumed by the shell CLI,
terminal setup, preflight/quota checks, pricing, Bicep infrastructure SKUs, and
the Kustomize application NodePool:

| Keys in `data` | Purpose |
|---|---|
| `DEFAULT_*` | CLI defaults, named after their environment variables |
| `APP_NODE_VM_SKU`, `APP_NODE_VCPUS` | Application-node SKU and vCPUs per node |
| `APP_NODE_RETAIL_PRODUCT`, `APP_NODE_RETAIL_METER` | Matching Linux on-demand retail product/meter for that SKU |
| `APP_NODE_REPLICAS`, `APP_NODE_MAX_NODES` | Static NodePool replicas and node limit; quota/pricing use the replica count |
| `ACR_SKU_NAME`, `KEY_VAULT_SKU_NAME` | Container Registry and Key Vault service tiers |
| `STORAGE_SKU_NAME`, `STORAGE_ACCESS_TIER` | Blob Storage redundancy SKU and access tier |
| `AKS_SKU_NAME`, `AKS_SKU_TIER`, `LOG_ANALYTICS_SKU_NAME` | AKS Automatic/Standard and the supported Log Analytics pay-as-you-go SKU |
| `POSTGRES_STORAGE_GB` | Provisioned and estimated PostgreSQL storage |

Values are strings because this file is also a native Kubernetes ConfigMap.
`DEFAULT_PROJECT_PREFIX` supplies the `ethel` prefix for opt-in resource group creation.
Kustomize replacements populate the NodePool; always render the overlay rather
than applying the placeholder base NodePool file directly. No generation step
or additional configuration parser is needed. Never put secrets, identities,
subscription IDs, or environment-specific values in this tracked file.

Change a node SKU together with its vCPU count and matching retail product/meter;
the current pool and surcharge model assume Linux amd64 general-purpose nodes.
This is a repository-wide sizing baseline, not a new environment/CLI override.
Per-environment selections remain in azd (`azd env set <NAME> <VALUE>`), without
the `DEFAULT_` prefix. Explicit CLI options still take precedence over process
environment values, then the selected azd environment, then repository defaults.
Already-saved selections are not overwritten by editing a default.

Compatibility minima, supported tier/mode validation, security/networking
policy and resource API versions remain implementation constraints, not user
defaults. Alternate AKS modes and Log Analytics billing models are not supported
by this topology. Azure controls the SKUs of AKS Automatic's managed nodes; the
application-node SKU only applies to the separate Kustomize NodePool.
Dev-container tool versions remain installation pins rather than
cluster-version settings; keep kubectl compatible with the selected cluster.

These are demonstrator starting points, **not verified availability or sizing**.
Options override environment values, which override defaults; output labels the
source of each value. The commands do not save defaults to the azd environment.
`managed` is the only mode currently provisioned. Bicep creates the Foundry
account/project, two model deployments, private endpoint and DNS; the account
key is synchronized to Key Vault after deployment. Model versions, quota,
regional availability and compatibility with the pinned Flow adapters are not
validated by `diagnose`; verify them before billable provisioning.

Results are summarized as **PASS** (checked), **FAIL** (needs attention), or
**UNKNOWN** (not verified). Terminal `diagnose` output folds passing checks
into one count and lists FAIL and UNKNOWN checks with their details in a compact
table. FAIL is red, UNKNOWN amber, and PASS green unless color is disabled.
With `--verbose`, the footer lists remediation steps and commands (replace any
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

Interactive CLI commands use Gum's styled Markdown, readiness summary tables,
and animated spinners around real work. There are no
artificial splash-screen delays or handwritten animation loops.
Running `./azethel` without arguments always shows help. Use `./azethel menu`
or its alias `./azethel ui` to open the Bubble Tea UI explicitly. Guided setup
walks through native sign-in, confirmed targets, regions, refs, readiness,
optional estimates and optional infrastructure provisioning. Individual tasks
are also accessible directly; estimates use saved/default settings. Sign-in
and target selection change local tool state; target selection can also create
a resource group after confirmation. Neither starts infrastructure provisioning.
Other Azure operations remain available through raw passthrough commands.
Interactive text commands show the azEthel ASCII logo, with the CLI version
and a clickable Azure Dashboard link on one line beneath it. Narrow terminals
use a compact banner. Use `--verbose` for effective settings, report details,
and managed change summaries. Version output, shell completions, JSON
reports, native `az`/`azd` output and the full-screen menu keep their own formats.
Managed text commands end with `Total time: min:sec` on stderr, including after
failure or cancellation. Minutes can exceed 59; JSON reports omit this footer.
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

For read-only preflight, use the shared defaults or override selected settings:

```bash
./azethel diagnose
./azethel diagnose --location northeurope --postgres-sku-name Standard_D4s_v3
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
result. What-if and the configured application-node vCPU minimum do not guarantee live allocation,
system/surge capacity, all quotas, future Key Vault access or app readiness.
The managed-domain preview check
(`--managed-domain`) does not grant consent, install extensions, or register
anything. No command silently changes refs, sizes, regions, providers, or
features. Options passed to `diagnose` do not configure `azd`.

Pricing is exclusively an explicit, read-only `./azethel estimate` operation;
it uses the displayed environment values or defaults unless options override
them. It looks up the application-node sizing in `config/settings.json` and includes currently
matchable AKS Automatic charges, the selected ACR tier, 50 GB of Blob data at
the selected access tier and redundancy, 5 GB of
monthly Log Analytics ingestion, and the configured PostgreSQL storage. PostgreSQL
compute is based on the displayed PostgreSQL SKU and tier. It reports a partial
subtotal only for items whose current primary retail prices are unambiguous.
The total remains `UNKNOWN`: Gateway/load
balancer/public IP, networking, extra user nodes and system-surge nodes,
excess backup, Key Vault operations, ACR build/image usage beyond the selected tier's
allowances, and AI model deployment and usage are not included. Assumptions
include 730 hours per month, no separate customer VM charge for AKS Automatic's
hosted system nodes,
and sufficient PostgreSQL backup allowance.

AKS automatically creates the `system-surge` NodePool for critical add-ons.
Unlike hosted system nodes, its VMs run in the AKS-managed resource group and
are billable. They can remain necessary for add-ons, not just during upgrades;
deleting them can disrupt services or cause AKS to recreate them. The application
NodePool is configured separately. See
[Microsoft's NodePool documentation](https://learn.microsoft.com/en-us/azure/aks/node-auto-provisioning-node-pools#review-default-node-pool-configuration).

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
validate current settings against Azure, create shared infrastructure with
PostgreSQL disabled when needed, securely generate/store the administrator
secret, then provision PostgreSQL and verify deployed resources. There are no
manual phase switches or password prompts. Provisioning retries known Azure
operation conflicts only when the attempt reports no known permanent error.

The API server subnet explicitly retains its
`Microsoft.ContainerService/managedClusters` delegation, required by
[AKS API Server VNet Integration](https://learn.microsoft.com/azure/aks/api-server-vnet-integration).
Without it, redeployment can fail with `SubnetMissingRequiredDelegation` when
Azure tries to remove a delegation used by AKS. After updating the template,
rerun `./azethel provision` against the same environment; do not delete the
cluster, subnet or partially created resources to recover from this error.

The Bicep module graph completes networking and shared services before
identities/RBAC, and identities/RBAC before AKS. The PostgreSQL private DNS
zone and VNet link are created only when PostgreSQL is enabled. Foundry uses
the independently selected AI region; its private endpoint and OpenAI private
DNS zone attach to the existing AKS VNet and `aks-user` subnet.
Provisioning grants the deployment identity Cognitive Services OpenAI User on
the Foundry account. The AKS admin override does not change this recipient.
Rerun provisioning to apply the assignment to an existing account; Azure RBAC
propagation can take time. Private network access is still required.
Workload federation waits for the AKS OIDC issuer. PostgreSQL depends on the
network and bootstrap identity; its Entra administrator follows the server.
Independent modules may run concurrently; artificial sequential dependencies
are not added.

`provision` also creates a Microsoft Foundry `AIServices` account, the
`ethel` project, an embedding deployment (`text-embedding-3-large` v1,
`Standard`, 10 capacity units) and an inference deployment (`gpt-5.4-mini`
2026-03-17, `DataZoneStandard`, 10 units). These are shared defaults in
[config/settings.json](config/settings.json); model usage
is metered separately and excluded from `estimate`. `AZURE_AI_LOCATION` is
independent of `AZURE_LOCATION`, and both default to Sweden Central.
Provisioning currently supports only `AZURE_AI_MODE=managed`. `--skip-postgres`
does not omit Foundry. ARM validation is not proof of available model quota,
allocation, or compatibility with EthelFlow's preview/file API paths.

The Foundry account has public network access disabled. A private endpoint in
the existing VNet and its linked OpenAI private DNS zone provide the account
hostname to AKS; the model key is never emitted as a deployment output or saved
in azd.
After provisioning and once namespace `ethel` exists, render/apply the
namespace-scoped, nonsecret runtime resources for the explicitly selected
environment:

```bash
kubectl apply -f k8s/base/namespace.yaml
./scripts/render-foundry-runtime.sh <azd-environment> \
  | kubectl apply -f -
```

Confirm `kubectl config current-context` first. Apply only the namespace file;
the full Kustomize base also creates a potentially billable application
NodePool. The renderer reads only
nonsecret endpoint, alias, identity, tenant and vault values from that azd
environment. It creates the model-catalog ConfigMap, `ethel-runtime`
ServiceAccount and Key Vault CSI `SecretProviderClass`; it does not create
application pods or materialize a Kubernetes Secret by itself.

The selected Key Vault source is configured by `AZURE_AI_ACTIVE_KEY` (`key1`
by default; `key1` or `key2`). For a staged rotation, save the other key with
`azd env set AZURE_AI_ACTIVE_KEY key2`, then rerun the confirmed `provision`
reconcile.
After CSI sync, roll and verify every opted-in Flow consumer before regenerating
the old account key. Environment variables and cached Flow clients do not
hot-reload; with one replica, a restart can briefly interrupt requests.

Only authorized EthelFlow pod templates should opt in: use service account
`ethel-runtime`, label the pod template
`azure.workload.identity/use: "true"`, mount CSI class
`ethelflow-ai-provider`, and reference `ethel-ai-provider` / `api-key` as
`ETHELFLOW_PROVIDER_AZETHEL_API_KEY` through `secretKeyRef`. The CSI mount is
required before the synchronized Secret exists. Mount the catalog at
`/etc/ethelflow/catalog.yaml` and set
`ETHELFLOW_MODEL_CATALOG_PATH=/etc/ethelflow/catalog.yaml` on Flow processes
that consume it. Do not inject the model key into EthelApp, unrelated
application pods, or system pods. Full Flow workload manifests, rolling
rotation, and in-cluster API smoke tests are still pending. The runtime
identity has vault-scoped secret-read permission, so restrict Kubernetes
namespace RBAC and pod create/exec access; this handoff is not per-secret Azure
RBAC isolation.

Provisioning grants **Azure Kubernetes Service RBAC Cluster Admin** at the AKS
cluster scope. By default the recipient is the signed-in deployer (human or CI
identity), so dev/test needs no separate role assignment or Entra group.
This role grants full control of Kubernetes resources, including secrets.
Azure CLI and azd must authenticate as the same deployer.

To grant the role to someone else, set `AKS_CLUSTER_ADMIN_PRINCIPAL_ID` to the
recipient's **Entra object ID** in the cluster tenant (not an app/client ID).
Save it in the selected azd environment with
`azd env set AKS_CLUSTER_ADMIN_PRINCIPAL_ID <object-id>`, or inject it into the
process environment. A saved value takes precedence; an empty effective value
uses the deployer. For example, with no saved override, set
`CI_AKS_ADMIN_OBJECT_ID` in the CI job, then run:

```bash
AKS_CLUSTER_ADMIN_PRINCIPAL_ID="${CI_AKS_ADMIN_OBJECT_ID:?Set the AKS admin object ID}" \
  ./azethel provision --yes --skip-postgres
```

The override changes only the recipient, not the identity that deploys. The
deployer still needs Azure role-assignment write permission. Provision logs both
object IDs and confirms the deployed recipient. Changing recipients does not
revoke an earlier grant; remove obsolete assignments after verifying access.
Role propagation can take several minutes.

AKS Automatic uses the `2026-06-02-preview` managed-cluster API for its custom
system and workload subnets. API-version availability and regional capacity
must still be checked in the target subscription.

### CLI walkthrough

Run these blocks **one at a time** from the checkout root in an interactive
terminal. Stop and resolve any failure before proceeding. This is an
infrastructure-only smoke test in Sweden Central, without PostgreSQL.

**1. Sign in to both tools with the same account and tenant.** Use your
organization's approved sign-in method. In a Dev Container or Codespace,
device-code login avoids waiting for a browser callback:

```bash
./azethel az login --use-device-code &&
  ./azethel azd auth login --use-device-code
```

**2. Save the Azure target once.** Replace `rg-my-team-smoke` with a dedicated
smoke-test group name. Select or create a dedicated azd environment if prompted.
If an azd environment is already selected, this command uses it; review that
environment and its subscription before confirming. To switch first, use
`./azethel azd env select <name>` for an existing environment, or use
`./azethel menu` → **Select Azure targets** to configure a different target.

```bash
./azethel create-or-use rg-my-team-smoke --location swedencentral &&
  ./azethel azd env list
```

`create-or-use` reuses the named group if it exists. Otherwise, it asks before
creating only that group in an allowed EU region. `--location` applies only
to a new group; it does not change the application region in an existing azd
environment. The command saves the subscription, tenant and group in the
selected azd environment; it does not deploy infrastructure. To run it
without prompts, pass `--yes` with a saved azd subscription and review
the target and effective location beforehand.

**3. Run read-only checks and review the estimate.** Keep the same location and
PostgreSQL selection for preflight, validation and provisioning. Required
providers must be registered for validation; review `diagnose --verbose` for
blockers rather than skipping a failed check. The estimate is a partial retail
baseline, includes a PostgreSQL line item, and is not the price of this smoke test.

```bash
./azethel diagnose --location swedencentral --skip-postgres --verbose &&
  ./azethel validate --location swedencentral --skip-postgres &&
  ./azethel estimate --location swedencentral
```

**4. Optionally provision billable infrastructure.** Run this only after
reviewing the target, checks and cost. Leave the confirmation prompt enabled.
Deployed validation runs only if provisioning succeeds.

```bash
./azethel provision --location swedencentral --skip-postgres &&
  ./azethel validate --deployed
```

**5. Optionally clean up.** Verify that the currently selected group is your
dedicated smoke-test group. This deletes the **entire resource group and all
its resources and data**; type its name only after reviewing the target.

```bash
./azethel deprovision
```

### Target and validation behavior

If targets are missing, terminal `validate` and `provision` (without
`--create-resource-group`) offer to fill them in and continue. They only
offer existing groups and save targets only after confirmation. Shell
`AZURE_ENV_NAME`, `AZURE_SUBSCRIPTION_ID`, `AZURE_TENANT_ID` and
`AZURE_RESOURCE_GROUP` are suggestions when selecting missing targets, not
overrides. Non-interactive runs require a preconfigured target. Switch between
saved targets with `azd env select <name>` from this checkout.

AKS Automatic requires `Microsoft.PolicyInsights` for Azure Policy deployment
safeguards. `diagnose` reports registration state; `validate` makes no Azure
changes and requires all providers checked by preflight to be registered.

After you confirm `provision`, it registers any required providers not already
registered, waits for completion, and verifies each registration before saving
azd settings or deploying resources. This includes providers for the current
infrastructure and AKS Automatic safeguards, including `Microsoft.PolicyInsights`.
Already-registered providers are left unchanged. This subscription-level change
is separate from resource creation and is not rolled back if a later deployment
fails. The deployment identity must be permitted to register providers (the
Azure `Microsoft.Resources/subscriptions/providers/register/action` operation).
If a provider is already registering, provisioning waits; ambiguous or
unregistering states stop safely for administrator review. Resource-group
deletion is not needed to recover from a provider-registration failure.

If `azd auth login` stalls in a Dev Container or Codespace, see the
[device-code login instructions](#codespaces-and-dev-containers-recommended).

`provision` prompts for confirmation in an interactive terminal; use `--yes`
for an explicitly approved noninteractive run. It is **infrastructure-only**,
not an application deployment, and does not automatically invoke `diagnose`.
Review the preflight and its limitations before provisioning.
Provision independently verifies matching Azure CLI/azd principals, compiles
Bicep, and checks the regional AKS version, application node SKU and known
quota shortfalls. If Azure cannot report quota, provisioning warns and leaves
enforcement to Azure; `diagnose` still reports the check as unknown.
Preflight runs in two stages:

1. Before requiring a resource group, verify matching Azure CLI/azd identities,
   subscription settings, regional AKS/node/PostgreSQL availability and quota.
   Collect independent regional issues and inspect effective permission metadata
   where accessible. Role names or permission enumeration alone do not prove
   that deployment is authorized.
2. After an existing group is selected or opt-in creation is confirmed, check
   its lifecycle state and matching soft-deleted Key Vaults, then run Azure
   provider-level template validation as the provisioning dry run. Deleting
   groups and retained vault names for this environment/group block deployment.

Missing provider registrations are listed and repaired after confirmation,
before the provider-level dry run, then rechecked. Unavailable permission
metadata produces a warning rather than rejecting a potentially valid caller;
provider validation still has to pass. Identity and role-assignment resources
remain owned by the idempotent Bicep deployment, not separate shell creation.
`diagnose` remains read-only and runs subscription/regional checks before its
group-dependent what-if preview; a missing group still prevents a green preview.
After validation, provision saves sizing settings and deploys infrastructure.
Opt-in group creation saves its target before creation so failed attempts can be retried.
After provisioning, it verifies the completed module
deployments and queries their resource IDs for existence/provisioning state.
Failed or incomplete validation stops the lifecycle with a nonzero exit.

The application region (`--location`) and the separate AI region each default
to Sweden Central. Saved azd values, shell settings and explicit options take
precedence over these defaults.

For the tested subscription, a 2026-12-07 read-only check found no unrestricted
small D/E-series app node in Switzerland North. Sweden Central listed the
configured node and had quota for it; this does not guarantee allocation or
adequate system-node/surge capacity. See the
[regional evidence and application decisions](.azure/deployment-plan.md#2026-12-07-regional-and-application-research)
and the newer [AI model review](docs/foundry-deployment-plan.md#2-evidence-and-gaps).

For an infrastructure smoke test, select an azd environment and set its
subscription and tenant as above. Select a
dedicated existing group and run `diagnose` and `validate` first with the same
location, or let `provision` create a unique group such as `rg-ethel-a7c92f10` after
confirmation:

```bash
./azethel provision --create-resource-group --location swedencentral
./azethel validate --deployed
```

Do not advance to deployed validation unless provisioning succeeds. With
automatic group creation, provider validation runs after the group exists;
`diagnose` cannot preview a group that does not yet exist. The region override
is saved by `provision`; it does not change the repository defaults or implement
the separately selected AI region.

List D-series SKUs without location or zone restrictions for the active Azure
CLI subscription, then check vCPU quotas:

```bash
az vm list-skus --location switzerlandnorth --resource-type virtualMachines \
  --size Standard_D --all --output json |
  jq -r '.[] | select(.restrictions == []) |
    (.capabilities | map({key:.name,value:.value}) | from_entries) as $c |
    [.name,$c.vCPUs,$c.MemoryGB,.family] | @tsv'
az vm list-usage --location switzerlandnorth --output table
```

The SKU columns are name, vCPUs, GiB and quota family. This conservative list
excludes zone-restricted sizes; use `--all --output table` without the jq
filter to inspect their restrictions. Check both the regional and matching
VM-family quota, leaving headroom for system and surge nodes. Availability and
quota do not guarantee allocation or that the size fits the workloads. To use a
different supported node, update the SKU, vCPU count and matching retail meter
together in `config/settings.json`, then rerun `diagnose`. [Request SKU access
from Azure Support](https://learn.microsoft.com/azure/azure-resource-manager/troubleshooting/error-sku-not-available)
if the desired size is restricted.

`--create-resource-group` manages one resource group per deployment lifetime:

- If the saved group exists, reuse it unchanged, including explicitly selected
   groups and targets from earlier CLI versions. A new prefix never switches it.
- If no target is saved, or Azure confirms the previous group is absent, choose
   `rg-<prefix>-<unique>` (`ethel` by default; override with `--project-prefix`).
   Bicep derives resource names from this group, avoiding names retained by the
   previous lifetime without separate per-resource suffixes or recovery flags.
- After confirmation, save the target and a pending-creation marker together in
   the selected azd environment **before** creating the group. Clear obsolete
   deployment outputs, create the group, verify it exists, then clear the marker.
   Pending attempts reuse the same name even if creation failed or was interrupted.
- Failures never automatically delete or abandon a group. Retry the same command
   to continue. An unreadable or ambiguous existence response stops safely rather
   than choosing a different target. A generated-name collision is not adopted.

Group creation is billable and happens before provider-level validation; the
saved target and any created resources remain if later validation/deployment
fails. Sizing settings are saved after validation. Without the flag,
provisioning requires the selected existing group and never creates or rotates it.

For a complete create/delete/create cycle, keep the same azd environment:

```bash
./azethel provision --create-resource-group
# Destructive: review and type the selected group name to confirm deletion.
./azethel deprovision
# A new lifetime gets a new group and fresh resource names.
./azethel provision --create-resource-group
```

Retained resources do not require purging or recovery for the next lifetime.
If the current group still exists but its vault name is retained, preflight
stops instead of silently abandoning the group. Review and finish that lifetime
with `deprovision` before starting a fresh one. `validate` and `diagnose` never
rotate targets or create resources.

Transient Azure operation conflicts during `azd provision` are retried up to
three times, waiting 30, 60, then 120 seconds within the phase's one-hour time
limit. Retries reuse the same target, settings, and secrets. Permission, template,
quota, policy, timeout, and cancellation failures are not automatically retried.
If provisioning still fails, its captured stdout and stderr are printed before the
lifecycle error; review that native diagnostic rather than the exit code alone.
`Deploy network, shared services, identities and AKS` creates core infrastructure with
PostgreSQL disabled, before generating/storing the password. A failure there
does not identify PostgreSQL as the failing resource. No later lifecycle steps
run after a failure, but Azure resources already created are not rolled back.
Review partial deployment state before retrying `./azethel provision`; redact
sensitive details from native diagnostics before sharing them.

If AKS creation or an extension stalls, inspect the failed operations before
deleting the group; its ARM deployment history is removed with it:

```bash
group=$(azd env get-value AZURE_RESOURCE_GROUP)
subscription=$(azd env get-value AZURE_SUBSCRIPTION_ID)
az deployment operation group list --resource-group "$group" \
  --subscription "$subscription" --name aks \
  --query '[].{resource:properties.targetResource.resourceName,state:properties.provisioningState,code:properties.statusCode}' \
  --output table
az monitor activity-log list --resource-group "$group" \
  --subscription "$subscription" --offset 2h --status Failed --output table
```

`validate` compiles Bicep and validates effective settings without creating
resources or saving deployment settings. Only confirmed interactive target
setup can update the azd target. Validation uses an inert PostgreSQL password placeholder,
never reads the real password, and does not prove secret access, live capacity,
application health or full configuration-drift compliance. `--deployed` additionally
checks the deployed network/DNS, shared services, identities, AKS and optional
PostgreSQL/administrator resources. It requires a successful prior deployment;
missing resources or failed provisioning states fail validation. Validation uses
the saved `PROVISION_POSTGRES=false` selection unless explicitly overridden with
`--skip-postgres=false`; provision itself still defaults PostgreSQL on.

Defaults come from the same `config/settings.json` as `diagnose`.
Options override environment settings, which override repository defaults.
Unlike read-only commands, `provision` persists
effective infrastructure settings to the selected azd environment.
PostgreSQL is enabled by default; omit it explicitly or override sizing:

```bash
./azethel provision --yes --skip-postgres
./azethel provision --yes --location northeurope \
  --postgres-sku-name Standard_D4s_v3 --postgres-sku-tier GeneralPurpose
```

Within the same lifetime, `--skip-postgres` does not delete an existing server
or overwrite its saved settings or secret reference. Starting a new lifetime
clears obsolete deployment outputs, including that reference. Core-only previews and provisioning use
temporary PostgreSQL parameter defaults without checking its SKU. Raw `azd`
passthrough remains unchanged for advanced lifecycle operations;
`PROVISION_POSTGRES` is an internal Bicep switch, not an operator-managed
deployment phase.

The provisioning identity needs resource/role-assignment permissions plus
Key Vault secret list/get/set access. Provision checks a configured vault
before deploying infrastructure, or checks a new vault once it exists. After
an RBAC denial, `provision` offers to grant **Key Vault Secrets Officer** on the
deployment's vault only to the **verified deployer**, not the AKS admin override,
then retries while the grant propagates. No grant is made when access already
works. `--yes` approves the repair in noninteractive runs; use
`--fix-key-vault-access=false` to leave permissions unchanged. Updating a legacy
vault access policy still requires `--fix-key-vault-access` explicitly.

The repair requires permission to update the vault's authorization; otherwise
an administrator must grant access. It never changes networking or repairs a
vault outside the selected resource group. No password is generated or
replaced until secret metadata can be read.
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

### Change summaries

Managed commands print a **What changed** summary on stderr after attempting
changes when `--verbose` is set. By default, `create-or-use` shows a short
result; interactive confirmation still displays the target. A private, ignored
JSONL record is kept in `.azure/changes/` regardless of verbosity. Its path is
printed with the summary or when a later step fails. These records
survive resource-group deletion and include provider registration, vault access
repairs, secret storage (never the value), provisioning, deletion, and local azd
settings/target changes. They are local operation records, not an Azure audit log.

Entries distinguish attempted operations, successful tool calls, uncertain
results, what-if predictions, and observed deployed resource IDs. Success does
not imply something actually changed, predictions are not applied changes, and
observed resources are not a before/after diff. Raw `az`/`azd` passthrough,
external operations, and a complete inventory of Azure-created dependencies are
not tracked. No secret values, native command output, or full argument lists are
stored. Existing JSON report stdout remains unchanged.

### Deprovisioning infrastructure

Review the selected subscription and **all** contents of the selected azd
resource group before removal:

```bash
./azethel deprovision
# Explicitly approved noninteractive equivalent:
./azethel deprovision --yes
# Also permanently purge eligible soft-deleted Key Vaults:
./azethel deprovision --purge
```

Interactive removal requires typing the resource group's name. This deletes the
**entire selected resource group**, including resources/data not created by
azEthel. Use a dedicated group. The command displays the group/subscription,
verifies Azure context, waits for Azure's dependency-aware group deletion, and
verifies the group is absent before clearing cached deployment outputs and the
PostgreSQL secret reference. On deletion failure, local outputs are retained;
retrying after a completed or partially recorded cleanup is supported.

The azd environment, target selections, sizing settings and native logins are
preserved. The old group remains selected for audit and cleanup retries;
`provision --create-resource-group` checks it is absent before starting a new
lifetime with a unique group and fresh resource names. Failed or incomplete
deletion retains the existing target and outputs; provisioning never rotates
away from a group still present in Azure.
Nothing is purged by default. `--purge` is CLI-only and runs after group
deletion is verified, including on retries when the group is already absent.
It permanently deletes only soft-deleted Key Vaults whose original resource
group, subscription and azEthel deployment tags match the target. It requires
Azure permissions to list deleted vaults and purge them. It does not purge other
resource types. New vaults default to no purge protection:
`data.KEY_VAULT_ENABLE_PURGE_PROTECTION` in `config/settings.json` is the string
`"false"`; set it to `"true"` to opt in to protection. Enabling it is irreversible
for that vault; the default omits the property rather than disabling existing protection.
Soft-delete retention remains seven days. Existing protected vaults stay
protected: Azure does not allow disabling purge protection, and changing the
default does not disable it. Azure blocks purge of those vaults until retention
expires. The command reports protected vaults
and exits nonzero even when group removal succeeded; their names may remain
unavailable during retention.
Azure manages AKS-owned resource removal, but external resources/backups outside
the selected group are not explicitly deleted; review residual resources/costs.
Provisioning and read-only checks passed in the reviewed environment.
Destructive teardown/recreation acceptance is still pending.

### Deploying workloads to existing infrastructure

This is separate from the infrastructure-only walkthrough above and requires
private PostgreSQL. Select the saved azd environment and complete the
[one-time prerequisites](docs/workload-deployment-plan.md#4-implementation-finish-line-and-manual-cli-test)
for PostgreSQL extensions and managed AKS Gateway API and domain.

Before deploying, run the read-only check. It does not build images or write to Azure
or Kubernetes:

```bash
./azethel deploy --check
```

Only after that passes, run the billable rollout interactively and review the
target and public-exposure confirmation:

```bash
./azethel deploy
```

Deploy builds the reviewed pins, runs database bootstrap and migrations, and
rolls out App and Flow. The default Flow pin is patched at build time to
verify, rather than create, the PostgreSQL extensions installed by bootstrap.
Alternate Flow refs must support migrations without PostgreSQL admin privileges.
Deploy prints the public App URL only after a trusted
HTTPS readiness check succeeds. A first live rollout and browser acceptance
have not yet been verified. In a regular browser, verify the login, chat,
document retrieval, attachments and OCR journey from the handoff checklist.
An HTTPS health check does not replace that test. If a rollout fails, use the
checklist's release-lock recovery steps rather than rerunning `provision`.

### Try document retrieval

The three [Northstar Learning Lab demo documents](demo/documents/) are
fictional and safe to upload. Download the `.txt` files from the repository
to your computer, sign in, and select the `ethz` workspace. In Bundles, create
a bundle. In Assets, upload the files and use **Add to bundle** for each one.
In Bundles, select the bundle and use **Ensure indexing** if needed; wait for
the files' index statuses to indicate they are ready. Select that bundle in a
new chat before asking:

| Prompt | Expected information |
|---|---|
| When and where is the open house? | 14 October 2027, Cedar Hall, Lakeside Learning Centre |
| What happens after the break? | Inclusive course design at 15:20 |
| How many chairs are set out, and when do doors open? | 40 chairs; 13:15 |
| What is the projector fallback, and who leads operations? | Printed large-format charts; Anton Vale |

These are upload-ready examples, not pre-ingested data. Indexing and model
calls use the deployed services and may incur costs. Remove the demo assets
and bundle when finished. See the [browser acceptance checklist](docs/workload-deployment-plan.md#4-implementation-finish-line-and-manual-cli-test) for attachments and OCR.

## Initial EthelApp administrator

The pinned App bootstrap script uses the fixed internal login name
`ethelapp_admin`. With the default internal authentication, the first rollout
generates a unique random password and stores it in the selected Key Vault as
`ethelapp-admin-password`. It saves only the secret reference in the selected
azd environment. `deploy --check` remains read-only and reports that creation
is pending. Retrieve the password securely using the Key Vault secret view,
and keep it in an approved password manager; neither CLI output nor logs print
the password. It is not a shared or hardcoded default.

To supply your own password from the start, use a private regular file (mode
0600 or stricter, absolute path) containing at least eight bytes:

```bash
./azethel deploy --admin-password-file /absolute/path/to/password-file
```

If the secret already exists, normal deploy reuses it and preserves the
database password; an override does not silently rotate it. To change the
deployed login later without rebuilding or rerolling workloads:

```bash
./azethel deploy --reset-admin-password
# Or: ./azethel deploy --reset-admin-password --admin-password-file /absolute/path/to/password-file
```

Reset stages a new Key Vault secret, runs the pinned App's `--reset-password`
database Job, and updates the durable secret only after that Job succeeds.
It requires secret-set and secret-delete access. If interrupted after the
database changes but before the durable secret is updated, the staged secret
retains the new password and the release lock remains for manual reconciliation;
do not clear the lock or retry before inspecting both. Existing sessions may
remain valid. The bootstrap Job reads the password from a mounted secret file.
This internal-password path is for dev/test, not production.

If an installation explicitly uses `ETHELAPP_AUTH_MODE=oidc`, there is no internal
password to deliver: the intended user signs in through the configured
identity provider and an operator must explicitly promote that existing
account. The workload CLI supports internal auth only; it does not automate
OIDC setup or first-user promotion.

`azure.yaml` stays infrastructure-only.

Readiness collection is shared separately from Gum presentation. A Deploy to
Azure button is not implemented.
