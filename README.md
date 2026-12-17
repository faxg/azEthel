# azEthel

azEthel deploys EthelApp and EthelFlow on Azure Kubernetes Service (AKS), with
private PostgreSQL, Blob Storage, and Microsoft Foundry models. Only EthelApp
is exposed over public HTTPS.

**Dev/test only:** this is not a production or high-availability deployment.
Provisioning and workload deployment incur Azure charges. Teardown deletes
the entire selected resource group and its data.

| Operation | Command | Effect |
|---|---|---|
| Check infrastructure and costs | `diagnose`, `validate`, `estimate` | Read-only Azure checks; partial retail estimate |
| Provision infrastructure | `provision` | Confirmed, billable changes; no workloads |
| Check workload prerequisites | `deploy --check` | Read-only |
| Deploy workloads | `deploy` | Confirmed image builds, database setup, and rollout |
| Delete the environment | `deprovision` | Confirmed deletion of the **whole resource group** |

Run commands as `./azethel <command>` from the checkout root.

## Documentation

- [Architecture](docs/architecture.md): components, networking, identities, and configuration.
- [Workload runbook](docs/workload-runbook.md): prerequisites, releases, recovery, and acceptance.
- [Foundry integration](docs/foundry-integration.md): models, credentials, and rotation.
- [Portal deployment](docs/portal-deployment.md): deployment form, recovery, and template maintenance.

## Get started

### Deploy from the Azure Portal

[![Deploy to Azure](https://aka.ms/deploytoazurebutton)](https://portal.azure.com/#create/Microsoft.Template/uri/https%3A%2F%2Fraw.githubusercontent.com%2Ffaxg%2FazEthel%2Fmain%2Finfra%2Fportal%2Fazuredeploy.json)

The Portal form provisions infrastructure **and deploys workloads** without a
local CLI. It uses shared defaults and [reviewed source pins](config/sources.json).
It requires subscription-level permissions and explicit consent to billable
changes and the AKS managed-domain preview.

Follow [Portal deployment](docs/portal-deployment.md) for permissions and form
settings. After deployment, open `APP_URL` and sign in as `ethelapp_admin`.
`ADMIN_PASSWORD_URL` opens Key Vault; select `ethelapp-admin-password`, its
current version, then **Show Secret Value**. The form's PostgreSQL password is
a separate credential.

### Deploy with the CLI

[Open in GitHub Codespaces](https://codespaces.new/faxg/azEthel?quickstart=1)
or use VS Code **Dev Containers: Reopen in Container**. The
[Dev Container](.devcontainer/) installs pinned tools and runs fast checks on
creation, including the terminal UI build. Rebuild it after changing tool pins.
No Docker socket or host credential directory is mounted.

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

`menu` (alias `ui`) opens guided setup for sign-in, targets, regions, checks,
costs, provisioning, and workload deployment. Provisioning requires readiness
to pass in the same session; provisioning and rollout each ask for confirmation.
Use arrows and Enter to navigate, Esc to cancel or go back, and `q` to quit
when idle. Results are session-local; confirmed settings persist.

Azure CLI and azd have separate login caches, persisted in private container
volumes. Keep ignored `.azure/` environment state private and preserve it
between runs. Starting the CLI does not sign in or provision resources.

## CLI walkthrough

This infrastructure-only walkthrough uses a dedicated resource group in
Sweden Central and omits PostgreSQL. Stop if a check fails.
[Workload deployment](#deploy-workloads) requires PostgreSQL.

### 1. Sign in and select a target

Use your approved login method and the same account and tenant for both tools.
For device-code sign-in, never share the codes:

```bash
./azethel az login --use-device-code &&
  ./azethel azd auth login --use-device-code
```

Use **Select Azure targets** in the menu to choose the subscription, group, and
azd environment. Alternatively, select an environment with
`./azethel azd env select <name>`, then create or reuse a dedicated group:

```bash
./azethel create-or-use rg-my-team-smoke --location swedencentral &&
  ./azethel azd env list
```

Replace `rg-my-team-smoke` with your own group. Creation requires confirmation;
`--location` affects only new groups. **Select locations** saves application
and AI regions independently. Shell target variables suggest missing values;
they do not override a saved target.

### 2. Run read-only checks

```bash
./azethel diagnose --location swedencentral --skip-postgres --verbose &&
  ./azethel validate --location swedencentral --skip-postgres &&
  ./azethel estimate --location swedencentral
```

- `diagnose` checks tools, source refs, Azure identity and targets, providers,
  regional SKUs, minimum quota, and ARM what-if. It does not register providers
  or fetch prices. `--managed-domain` adds a preview-registration check.
- `validate` compiles Bicep and runs provider validation with an inert password.
  Missing targets can be selected and saved after confirmation.
- `estimate` reports **partial USD retail costs**, including PostgreSQL even
  for this walkthrough. AI usage, extra/surge nodes, Gateway, networking, and
  other usage charges are excluded; the total remains `UNKNOWN`.

FAIL or UNKNOWN is not readiness. Validation and what-if do not prove
allocation, model compatibility, secret access, or application health.

### 3. Optionally provision billable infrastructure

Review the target, regional availability, and costs. Keep the confirmation prompt:

```bash
./azethel provision --location swedencentral --skip-postgres &&
  ./azethel validate --deployed
```

Provisioning requires an existing group unless `--create-resource-group` is
used. It can register providers, grant the deployer AKS admin and Key Vault
access, and synchronize the Foundry key. PostgreSQL is enabled by default;
its password is generated or reused in Key Vault, with only a reference saved.
`--skip-postgres` never deletes an existing server. `validate --deployed`
checks resource existence and provisioning state, not workloads or full drift.

Failures and cancellation do not roll back changes. Inspect the reported phase
before retrying the same target. `--verbose` adds diagnostics and change
summaries; private operation logs are kept under `.azure/changes/`.

### 4. Optionally delete the smoke-test group

Verify the saved subscription and group. This deletes the **entire group,
including unrelated resources and data**. Review the target before typing
the group name to confirm:

```bash
./azethel deprovision
```

Deletion preserves the azd environment and logins; cached outputs are cleared
only after Azure confirms the group is absent. Nothing is purged by default.
`--purge` irreversibly removes matching eligible soft-deleted azEthel Key
Vaults; purge-protected vaults remain. External resources and backups may
still incur costs.

For a new deployment, `provision --create-resource-group` reuses an existing
saved group or chooses a fresh name after confirming the old group is absent.
Failed group creation retains the pending target for retry.

## Deploy workloads

Select a provisioned environment **with private PostgreSQL** and complete the
[prerequisites](docs/workload-runbook.md#prerequisites). Do not apply the
Kustomize base directly: it is not a release and can create a billable node.

```bash
./azethel deploy --check
```

If preflight passes, review the target, costs, and public exposure, then confirm:

```bash
./azethel deploy
```

The CLI builds reviewed sources in ACR, prepares databases and credentials,
runs migrations and dependency checks, and deploys verified image digests.
It reports the URL after trusted HTTPS readiness. Complete the
[browser checks](docs/workload-runbook.md#acceptance) afterward.
For failures, use [release recovery](docs/workload-runbook.md#recovery), not
infrastructure reprovisioning.

### Initial EthelApp administrator

Sign in as `ethelapp_admin`. The first rollout generates a password in Key
Vault (`ethelapp-admin-password`); azd stores only a reference. Retrieve it
through an authorized Key Vault secret view. `deploy --check` does not create
or print credentials, and repeat deployments do not rotate them.

For an initial override, use `--admin-password-file /absolute/path`: a regular,
non-symlink file with mode `0600` or stricter, containing 8-256 bytes.
To reset without rebuilding, run `./azethel deploy --reset-admin-password`;
the file option is also supported. Reset requires Key Vault secret set/delete
access and may leave existing sessions valid. See
[reset recovery](docs/workload-runbook.md#recovery). The CLI does not configure OIDC.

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

The files are not pre-ingested. Indexing and model calls incur usage charges;
remove the assets and bundle when finished.

## Configuration and automation

[Shared settings](config/settings.json) supply nonsecret defaults and sizing.
Application (`--location`) and AI (`--ai-location`) regions independently
default to `swedencentral`. Settings precedence is
`options > shell > saved azd settings > defaults`.
Saved targets and outputs belong to the selected azd
environment; shell target variables are suggestions, not overrides.
`provision` saves effective infrastructure settings; read-only checks do not.

- Interactive output shows the CLI version and Azure Dashboard link.
  `--verbose` adds detail; `--no-color` / `NO_COLOR` and `--no-progress`
  disable color and animation. Redirected output is plain.
- `diagnose`, `refs`, `estimate`, and `version` support `--output json`.
  `diagnose` and `refs` exit nonzero for FAIL or UNKNOWN. An estimate can
  succeed with missing prices; inspect `cost`. Usage errors exit 2.
- `./azethel az ...` and `./azethel azd ...` pass commands through unchanged,
  **bypassing azEthel checks and confirmations**.
- Use `--yes` only for explicitly approved noninteractive changes.
  `./azethel completion bash` generates completions; `zsh`, `fish`, and
  `powershell` are also supported.

For existing environments, follow [updates and recovery](docs/architecture.md#updates-retries-and-recovery).

## Local validation

Tests require ShellCheck, Bats-core 1.5+, util-linux `script`, and `envsubst`
in addition to the CLI tools. Deploy tests need Python 3; terminal tests need
Go 1.26+. These checks do not provision resources:

```bash
bash tests/run.sh                       # lint and fast tests
bash tests/run.sh tests/deploy.bats      # deploy checks, including bootstrap unit tests
bash tests/run.sh tests/terminal.bats    # focused Go build/tests and terminal checks
bicep build infra/main.bicep --stdout >/dev/null
kubectl kustomize k8s/base >/dev/null
```

Use the smallest relevant test selection; see [validation guidance](AGENTS.md).
`--all` is reserved for explicit full validation or a merge/release gate.
The CLI uses [Semantic Versioning](https://semver.org/); releases update
`cli_version` in [azethel](azethel). The `0.x` API is unstable.
