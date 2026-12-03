# azEthel development handoff

The consolidated checkpoint, remaining gates, and Codespaces resume prompt
now live in the [deployment plan](.azure/deployment-plan.md#current-implementation-and-codespaces-handoff).
Use that plan as the current source of truth; the details and historical host
results below provide supporting context.

## Current state

- The [approved deployment plan](.azure/deployment-plan.md) remains the source
  of truth: AKS Automatic, one dedicated on-demand `Standard_D8as_v5` app
  node, azd with clean Bicep, staged PostgreSQL, and Kustomize for workloads.
- The CLI provides `doctor`, `refs`, `estimate`, and raw `az`/`azd`
  passthrough. `doctor --check-azure` compares the selected azd subscription
  and tenant with the active Azure CLI context without switching them or
  printing the IDs in the comparison. That check does not verify Azure RBAC
  or deployment readiness. The CLI banner is now the single line
  `==[ azEthel ]==`; passthrough output remains untouched.
- The Bicep foundation and Kustomize namespace/static app-node pool exist. No
  Azure resources have been deployed. Do not apply the overlay: it can
  allocate a billable node, and the workloads are not ready.
- The container now uses a digest-pinned Go 1.27 Bookworm image and pinned
  Features for Python, Azure CLI/Bicep, azd, and kubectl. Only Azure kubelogin
  retains a custom checksum-verified installer. The new image has not been
  built or accepted yet. The Python suite passes in the existing Python-based
  environment; that does not validate the replacement image.
- The [post-create hook](.devcontainer/setup.sh) automatically installs the
  Python CLI into the container-only `/opt/azethel-venv` as `vscode`, checks
  dependencies and CLI help, and blocks attachment until setup finishes.
  No host venv, manual setup, or activation is needed. The Python CLI has not
  yet been replaced by Go. Copilot installation/account access and the rebuilt
  Codespaces gate remain unverified.

## Resume here

1. Commit and push the current handoff and extension configuration before
   creating the Codespace. Follow the [switching checklist and fresh-chat prompt](.azure/deployment-plan.md#switching-to-codespaces);
   this local chat and its custom SDK tools are not guaranteed to migrate.
2. Rebuild the container, wait for automatic setup to finish, then run the
   [first manual test](#first-manual-test). Keep it local:
   no Azure sign-in, `azd provision`, or Kubernetes apply.
3. Resolve the [open ETHEL inputs](.azure/ethel-alignment.md): model and
   derivation configuration, separate migration/runtime database roles and
   secure bootstrap, hostname/TLS, and measured per-process resource sizing.
   Record confirmed answers in the alignment log; keep unknowns explicit.
4. Preserve the two PostgreSQL provisioning phases and the [deployment
   gates](.azure/deployment-plan.md). Only proceed to live validation when the
   target context and required access have been independently confirmed.
   Don't add workload manifests based on guessed inputs.

## Implemented Dev Container

The [Dockerfile](.devcontainer/Dockerfile) uses a digest-pinned Microsoft
Go 1.27 Bookworm Dev Container image with Git and Go tooling. Pinned
[Features](.devcontainer/devcontainer.json) add Python 3.12.16, Azure CLI
2.94.0, Bicep 0.49.2, azd 1.40.1, and kubectl 1.36.7. Helm, Minikube,
JupyterLab, and bundled Python linting tools are disabled. The Dockerfile
only installs Azure kubelogin 0.2.22 with verified amd64/arm64 checksums and
prepares the user-owned `/opt/azethel-venv` directory.
Use `kubectl kustomize` rather than installing a second renderer.
Features run after the Dockerfile build. The automatic
[post-create setup](.devcontainer/setup.sh) then creates the venv, installs
`requirements.lock` and the editable CLI, checks dependencies, and smoke-tests
CLI help. `waitFor: postCreateCommand` prevents attachment before it finishes;
setup failures remain visible. Use `./azethel` without manual setup, activation,
or touching a host `.venv`; its explicit interpreter works when a login shell
resets PATH. VS Code selects the same environment. Rebuild after tool or
Python dependency changes; ordinary source edits remain immediate.
The configuration also declares GitHub Copilot and Copilot Chat for editor
installation. These are not Docker-image credentials or a transferred chat;
sign in with an entitled GitHub account when prompted.
On Windows, prefer **Clone
Repository in Container Volume** to keep the Linux checkout off the OneDrive
bind mount and avoid sharing `.venv`, file modes, and line endings with the
host. A working, policy-approved container runtime is still a host prerequisite.

Do not use privileged mode, mount the host Docker socket or Azure/Kubernetes
credential directories, or bake credentials into the image. Features install
system tools during the build; the post-create Python CLI setup and day-to-day
commands run as the non-root user. If corporate proxy or certificate configuration is needed, use the
approved trust configuration rather than disabling TLS verification.

A container standardizes local tooling and filesystem permissions, not
Entra sign-in, Conditional Access, or Azure RBAC. For optional live checks,
sign in to `az` and `azd` explicitly inside the container using an approved
flow, then confirm the selected subscription and tenant before running
`doctor --check-azure`. Use only the access needed for the checks; don't
automatically sign in, register providers, or provision on container startup.

## First manual test

Wait for automatic post-create setup to finish in the freshly rebuilt
container, then run the commands below from the repository root. These are
optional local acceptance checks, not manual setup steps. Do not sign in to
Azure, apply the overlay, or provision resources.

```bash
go version
/opt/azethel-venv/bin/python -m unittest discover -s tests -v
/opt/azethel-venv/bin/python -m pip check
./azethel --help
./azethel az version --output json
./azethel azd version
./azethel az bicep build --file infra/main.bicep --stdout >/dev/null
kubectl kustomize k8s/overlays/azure-demo >/dev/null
kubectl version --client --output json
kubelogin --version
```

Pass criteria: every command exits zero, Azure CLI version output is valid
JSON, Bicep compiles, and Kustomize renders the overlay. If any command fails,
save the exact failure and resolve it before moving to live checks. Successful
rendering is not permission to apply the overlay or evidence that deployment
will work.

The [deployment plan's acceptance gate](.azure/deployment-plan.md#developer-environment)
also includes kubectl/kubelogin version checks and is the authoritative gate
for the first Codespaces session.

### Historical Python-image container acceptance (2026-12-03)

The previous Python-based Linux x86-64 image built successfully with the locked Python dependencies
and editable CLI installed. All 51 tests passed with the real checkout mounted
read-only, networking disabled, and no Azure sign-in. CLI help, Azure CLI/azd
passthrough, Bicep compilation, Kustomize rendering, and tool versions passed.
The `./azethel` launcher also passed from a login shell whose PATH omits the
virtual environment. These results do not validate the replacement Go/Features
image or its automatic Python CLI setup. Its rebuild and acceptance gate remain
pending; ARM64 and a hosted Codespaces session have not been accepted.

### Pre-container baseline (2026-12-03)

The same checks were attempted on the Windows host. CLI help and `az version`
passed (`2.94.0`), and Bicep compiled (`0.49.2`). The unit suite had 30 of 34
tests pass; all four source-resolution tests failed while `git ls-remote`
accessed a temporary `file:///C:/...` test fixture (exit 128). `azd` and
`kubectl` are not installed on the host, so their version and Kustomize checks
could not run. Re-run the full gate in the clean Linux container; if the
source tests still fail there, investigate before accepting the gate.

### Windows follow-up (2026-12-03)

After adding read-only CLI defaults, 44 tests passed and the same four
source-resolution tests failed when Git accessed their temporary local
`file://` fixtures (exit 128). Azure CLI `2.94.0` and Bicep compilation passed.
Neither `kubectl` nor standalone `kustomize` is installed, so rendering could
not run. The Windows shell could not launch the extensionless `./azethel`
script directly. These are historical host results, not the Dev Container's
acceptance result; do not deploy or apply the overlay.
