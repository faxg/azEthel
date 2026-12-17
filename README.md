# azEthel

azEthel deploys a standalone EthelApp and EthelFlow demonstrator on Azure
Kubernetes Service (AKS). It separates the Azure foundation from the application
release: you can inspect and provision infrastructure without deploying the
workloads. Only EthelApp is exposed over public HTTPS.

This is an isolated **dev/test demonstrator**, not a production or
high-availability architecture. Provisioning and rollout incur Azure charges;
deprovisioning deletes an entire resource group and its data.

A first deployment reached trusted HTTPS readiness on 2026-12-16. That is
historical evidence, not a live health check or proof of browser acceptance,
repeat rollout, capacity, or teardown/recreation.

## At a glance

```mermaid
flowchart LR
    User["Browser"] -->|HTTPS| App["EthelApp on AKS"]
    App -->|Internal API| Flow["EthelFlow on AKS"]
    App & Flow --> DB[("Private PostgreSQL")]
    Flow --> Blob["Azure Blob Storage"]
    Flow --> AI["Foundry models via Private Link"]
    Operator["Operator / azethel"] -->|Provision| Azure["Azure foundation"]
    Operator -->|Build and deploy| App & Flow
    Azure -.->|Provides| App & Flow
```

The diagram omits supporting identities, Key Vault, registry, DNS, and
observability; see the detailed [architecture](docs/architecture.md).
PostgreSQL is optional for infrastructure-only checks, but required for the
workloads. The Foundry region is selected independently from the application
region.

| I want to... | Start here |
|---|---|
| Inspect, provision, or remove a dedicated test environment | [CLI walkthrough](#cli-walkthrough) |
| Deploy or recover the application | [Deploy workloads](#deploy-workloads) and [workload runbook](docs/workload-runbook.md) |
| Understand networking, identities, and operations | [Architecture and lifecycle](docs/architecture.md) |
| Review model access, keys, or rotation | [Foundry integration](docs/foundry-deployment-plan.md) |

### Operating model

| Action | Command | Effect |
|---|---|---|
| Inspect readiness and costs | `diagnose`, `validate`, `estimate` | Read-only Azure checks; estimate is partial |
| Create or reconcile the foundation | `provision` | Confirmed, billable Azure changes; no workload release |
| Inspect or release workloads | `deploy --check`, then `deploy` | Check is read-only; confirmed release builds images and changes Azure/Kubernetes state |
| Remove a deployment | `deprovision` | Confirmed deletion of the **whole selected resource group** |

Commands above are shorthand for `./azethel <command>`. An interrupted
operation is not automatically rolled back. See
[updates and recovery](docs/architecture.md#updates-retries-and-recovery)
before retrying or changing an existing deployment.

## Get started

### Deploy from the Azure Portal

[![Deploy to Azure](https://aka.ms/deploytoazurebutton)](https://portal.azure.com/#create/Microsoft.Template/uri/https%3A%2F%2Fraw.githubusercontent.com%2Ffaxg%2FazEthel%2Fmain%2Finfra%2Fportal%2Fazuredeploy.json)

The button works once the generated template is published on `main` in this
public repository. It opens a settings form, then provisions the foundation
**and deploys the workloads** without a local CLI. This is billable and requires
subscription-level permissions and explicit consent to the AKS managed-domain
preview. Review [Portal deployment](docs/portal-deployment.md) before deploying.
The form asks for your target, application and AI regions, PostgreSQL password,
and deployment consent. It uses shared infrastructure defaults and the
[reviewed GitLab source pins](config/sources.json), not user-supplied repos or tags.
Sign in to Azure as the Entra user who should administer the deployment and
retrieve the App password. No administrator object ID needs to be entered.
After success, open the deployment's `APP_URL` output and sign in as
`ethelapp_admin`; `ADMIN_PASSWORD_URL` opens its generated password in Key Vault.
Select `ethelapp-admin-password`, its current version, then **Show Secret Value**.
The PostgreSQL password requested by the form is a separate credential.

### Deploy with the CLI

[Open in GitHub Codespaces](https://codespaces.new/faxg/azEthel?quickstart=1)
or use VS Code **Dev Containers: Reopen in Container**. The
[Dev Container](.devcontainer/) installs the pinned tools, builds the terminal
UI, and runs fast checks on creation. Rebuild the container after changing tool
pins. No Docker socket or host credential directory is mounted.

Outside a container, install Bash 4.4+, jq 1.6+, GNU coreutils, Git and curl.
[Gum](https://github.com/charmbracelet/gum) provides terminal styling and
interactive confirmations. Install [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli)
2.86.0+ with [Bicep](https://learn.microsoft.com/azure/azure-resource-manager/bicep/install),
[azd](https://aka.ms/install-azd), [kubectl](https://kubernetes.io/docs/tasks/tools/),
and [kubelogin](https://azure.github.io/kubelogin/install.html) for Azure
operations. Provisioning needs OpenSSL; workload rollout also uses `tar` and
`envsubst`. Help and version do not need Azure tools.

```bash
./azethel --help
./azethel version
bash scripts/build-tui.sh  # Go 1.26+; skip if the UI is already built
./azethel menu
```

`menu` (alias `ui`) opens the Bubble Tea UI. **Guided setup** walks through
native sign-in, target and region selection, source refs, readiness, and optional
estimates, infrastructure provisioning, and workload deployment. Provisioning
in the menu requires readiness to pass in the same session and asks for
confirmation. The read-only workload check and billable rollout are separate
menu steps; rollout repeats preflight and asks for confirmation.

Use arrows and Enter to navigate, Esc to cancel or go back, and `q` to quit when
idle. Results are session-local; confirmed settings persist. Cancellation does
not undo Azure changes. The provisioning timeline shows CLI phases, not live
per-resource progress.

Azure CLI and azd cache their logins separately. The Dev Container persists both
caches in private volumes, not in Git. Saved targets belong to the selected azd
environment in this checkout; keep ignored `.azure/` state private and preserve
it between runs. Starting the CLI never signs in or provisions anything.

## CLI walkthrough

Run each block from the checkout root and stop if a check fails. For this
infrastructure-only smoke test, use a dedicated resource group in Sweden Central
and omit PostgreSQL. [Deploy workloads](#deploy-workloads) needs PostgreSQL.

### 1. Sign in and select a target

Use your organization's approved login method. For device-code sign-in, use
the same account and tenant for both tools and never share the codes:

```bash
./azethel az login --use-device-code &&
  ./azethel azd auth login --use-device-code
```

In the menu, **Select Azure targets** lets you select an enabled subscription,
group, and azd environment. Alternatively, select your azd environment first
(`./azethel azd env select <name>`), then confirm a named smoke-test group:

```bash
./azethel create-or-use rg-my-team-smoke --location swedencentral &&
  ./azethel azd env list
```

Replace `rg-my-team-smoke` with your own dedicated group. `create-or-use` reuses
an existing group or creates only the named group after confirmation. Its
`--location` applies only to a new group. Use **Select locations** to save
application and AI regions independently. Shell target variables suggest
missing values; they never override a saved target.

### 2. Run read-only checks

```bash
./azethel diagnose --location swedencentral --skip-postgres --verbose &&
  ./azethel validate --location swedencentral --skip-postgres &&
  ./azethel estimate --location swedencentral
```

- `diagnose` checks tools, refs, Azure identity/target alignment, required
  providers, regional SKUs, minimum quota, and an ARM what-if. It does not
  register providers or look up prices; `--managed-domain` only checks preview
  registration. A failed or unknown check is not readiness.
- `validate` compiles Bicep and runs Azure provider validation with an inert
  PostgreSQL password. It does not change Azure resources; if targets are
  missing, it can offer to save an existing target after confirmation.
- `estimate` looks up a **partial USD retail estimate**, including PostgreSQL
  even for this smoke test. It excludes AI usage, extra/surge nodes, Gateway,
  networking, and other usage charges. The total remains `UNKNOWN`. It is
  not an invoice or a capacity check. AKS-hosted system nodes and billable
  `system-surge` nodes are distinct; do not remove managed nodes to reduce cost.

Neither Azure validation nor what-if proves service allocation, model
compatibility, Key Vault data access, or application health.

### 3. Optionally provision billable infrastructure

Review the confirmed target, regional availability, and costs. Preserve the
interactive prompt:

```bash
./azethel provision --location swedencentral --skip-postgres &&
  ./azethel validate --deployed
```

Without `--create-resource-group`, `provision` requires an existing group.
After confirmation it can register missing providers and repair the verified
deployer's Key Vault access on the selected vault. It deploys infrastructure,
grants AKS admin to the deployer by default, and synchronizes the Foundry key.
With PostgreSQL enabled (the default), it generates or reuses its password in
Key Vault and saves only a reference. `--skip-postgres` never deletes an existing
server. `validate --deployed` checks resource existence and provisioning state,
not workloads or complete configuration drift.

On failure, inspect the reported phase and native diagnostics before retrying
the same target; partial changes are not rolled back. Use `--verbose` for
details and change summaries. Managed operations keep a private, ignored log
under `.azure/changes/` without secret values; it is not an Azure audit log.

### 4. Optionally delete the smoke-test group

Verify the saved subscription and dedicated group first. This deletes the
**entire group, including unrelated resources and data**. Type the group name
only after reviewing the displayed target:

```bash
./azethel deprovision
```

Deletion preserves the azd environment and native logins. Cached deployment
outputs are cleared only after Azure confirms the group is absent. Nothing is
purged by default. `--purge` permanently deletes only matching eligible
soft-deleted azEthel Key Vaults; Azure blocks protected vaults. External
resources/backups may still incur costs. For a new lifetime,
`provision --create-resource-group` reuses an existing saved group, or chooses a
fresh name after confirming the old group is absent. Failed creation retries
retain the same pending target.

## Deploy workloads

Select an already provisioned environment **with private PostgreSQL** and
review the [one-time prerequisites](docs/workload-runbook.md#prerequisites).
Do not apply the static Kustomize base directly; it is not an application
release and can create a billable node.

```bash
./azethel deploy --check
```

If preflight passes, review the target, costs, and public exposure before
confirming the rollout:

```bash
./azethel deploy
```

The CLI builds the [reviewed source pins](config/sources.json) in ACR, bootstraps
databases and credentials, runs migrations and dependency checks, and deploys
App and Flow by digest. It reports the public URL after trusted HTTPS readiness.
Complete the [browser checklist](docs/workload-runbook.md#acceptance)
separately. If the rollout fails, follow the
[release-lock recovery](docs/workload-runbook.md#recovery); don't
rerun infrastructure provisioning to clear an application failure.

### Initial EthelApp administrator

The fixed internal login is `ethelapp_admin`. The first rollout creates a
unique password in Key Vault (`ethelapp-admin-password` by default); azd stores
only a reference. Retrieve it through the authorized Key Vault secret view.
`deploy --check` never creates or prints credentials.

For an initial override, pass `--admin-password-file /absolute/path` with a
private regular file (mode `0600` or stricter, not a symlink, 8 to 256 bytes).
Reruns do not silently rotate existing credentials. To change the password
without rebuilding workloads, run `./azethel deploy --reset-admin-password`
interactively; the same file option is supported. Reset requires Key Vault
secret set/delete access, uses the deployed App image, and may leave existing
sessions valid. See the [reset recovery steps](docs/workload-runbook.md#recovery).
The CLI does not configure OIDC or promote an OIDC user.

### Try document retrieval

Upload the fictional [Northstar Learning Lab files](demo/documents/) in the
`ethz` workspace. Create a bundle, add each uploaded asset to it, and wait for
indexing (**Ensure indexing** if needed). Select the bundle in a new chat:

| Ask | Expected information |
|---|---|
| When and where is the open house? | 14 October 2027, Cedar Hall, Lakeside Learning Centre |
| What happens after the break? | Inclusive course design at 15:20 |
| How many chairs are set out, and when do doors open? | 40 chairs; 13:15 |
| What is the projector fallback, and who leads operations? | Printed large-format charts; Anton Vale |

These are upload-ready examples, not pre-ingested data. Indexing and model
calls can incur costs. Remove the assets and bundle when finished.

## Configuration and automation

[Shared settings](config/settings.json) supply nonsecret defaults and sizing
to Bash, jq, Bicep, and Kustomize. Application (`--location`) and AI
(`--ai-location`) regions both default to `swedencentral` independently.
Supported options override shell settings, then saved sizing/regions, then
repository defaults. Targets and deployment outputs come from the selected azd
environment. `provision` persists effective infrastructure settings; read-only
checks do not. Change an app-node SKU, vCPU count and matching retail meter
together; the configured size is not measured workload capacity.

Interactive text shows the version and Azure Dashboard link. `--verbose` adds
detail; `--no-color` (or `NO_COLOR`) and `--no-progress` disable color and
animation respectively. Redirected output stays plain.
`diagnose`, `refs`, `estimate`, and `version` support `--output json`.
`diagnose` and `refs` exit nonzero for FAIL or UNKNOWN. `estimate` can succeed
with missing prices; inspect its `cost` object. Usage errors exit 2.

Put `az` or `azd` immediately after `./azethel` for raw passthrough. Native
commands keep their arguments, streams, working directory, and exit status;
they bypass azEthel confirmations and checks. `azure.yaml` is infrastructure-only.
Use `--yes` on guarded commands only for explicitly approved noninteractive
operations. Use `./azethel completion bash` (also `zsh`, `fish`, or `powershell`)
to generate shell completions. The CLI uses [Semantic Versioning](https://semver.org/);
bump `cli_version` in [`azethel`](azethel) when releasing. The `0.x` API is not stable.

### Updating an existing environment

Review the selected azd environment and proposed changes first. Infrastructure
and workloads have separate release paths:

1. For a foundation change, run the read-only checks, review Azure what-if and
   costs, then confirm `./azethel provision` on the same target. Follow with
   `./azethel validate --deployed`. Preserve `--skip-postgres` when reconciling
   an infrastructure-only environment that should remain without PostgreSQL:
   PostgreSQL is otherwise enabled by default. Provisioning does not update the
   App or Flow.
2. For a workload change, review the source contracts and any migration impact,
   then run `./azethel deploy --check` and confirm `./azethel deploy`. Rollout
   uses the reviewed pins in [sources.json](config/sources.json), not alternate
   refs supplied to `--check`. It reruns setup and migrations; a successful
   readiness check is not browser acceptance.
3. If a change fails, stop and inspect the failing phase and any still-running
   work before retrying. Follow the [recovery procedure](docs/workload-runbook.md#recovery)
   for workload locks and credential mismatches. Neither path promises automatic
   rollback or zero downtime.

Model or key changes require the separate
[Foundry change procedure](docs/foundry-deployment-plan.md#rotation-and-model-changes).

## Local validation

See [AGENTS.md](AGENTS.md) for the stopping rule and scoped validation commands.
The GitHub Actions workflow runs the same fast suite as `bash tests/run.sh`.
The runner also needs ShellCheck, Bats-core 1.5+, util-linux `script`, and
`envsubst`; deploy tests additionally need Python 3, and the terminal suite
needs Go 1.26+. Deploy fixture checks are local; none of these commands
provisions or applies resources:

```bash
bash tests/run.sh                       # lint and fast tests
bash tests/run.sh tests/deploy.bats      # deploy checks, including bootstrap unit tests
bash tests/run.sh tests/terminal.bats    # focused Go build/tests and terminal checks
bash tests/run.sh --all                 # explicit full validation or merge/release gate
bicep build infra/main.bicep --stdout >/dev/null
kubectl kustomize k8s/base >/dev/null
```
