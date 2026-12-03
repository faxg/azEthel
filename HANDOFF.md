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
- The preinstalled Linux x86-64 Dev Container passed its build and all 51
  tests. Copilot and Copilot Chat are declared in the editor configuration;
  their hosted installation, account access, and the first Codespaces gate
  must still be confirmed.

## Resume here

1. Commit and push the current handoff and extension configuration before
   creating the Codespace. Follow the [switching checklist and fresh-chat prompt](.azure/deployment-plan.md#switching-to-codespaces);
   this local chat and its custom SDK tools are not guaranteed to migrate.
2. Run the [first manual test](#first-manual-test) from a clean container
   rebuild. Keep it local: no Azure sign-in, `azd provision`, or Kubernetes
   apply.
3. Resolve the [open ETHEL inputs](.azure/ethel-alignment.md): model and
   derivation configuration, separate migration/runtime database roles and
   secure bootstrap, hostname/TLS, and measured per-process resource sizing.
   Record confirmed answers in the alignment log; keep unknowns explicit.
4. Preserve the two PostgreSQL provisioning phases and the [deployment
   gates](.azure/deployment-plan.md). Only proceed to live validation when the
   target context and required access have been independently confirmed.
   Don't add workload manifests based on guessed inputs.

## Implemented Dev Container

The [Dockerfile](.devcontainer/Dockerfile) uses a digest-pinned Python 3.12
Bookworm image (including Git) and pinned Azure CLI, Azure Developer CLI,
Bicep, kubectl, and kubelogin versions with verified binary checksums.
Use `kubectl kustomize` rather than installing a second renderer.
The image build installs dependencies from `requirements.lock` and the
editable CLI into `/opt/azethel-venv`; no startup installation hook is needed.
Use `./azethel` without activation or using a host `.venv`; its explicit
interpreter also works when a login shell resets PATH. VS Code selects the
same environment. Rebuild after dependency changes.
The configuration also declares GitHub Copilot and Copilot Chat for editor
installation. These are not Docker-image credentials or a transferred chat;
sign in with an entitled GitHub account when prompted.
On Windows, prefer **Clone
Repository in Container Volume** to keep the Linux checkout off the OneDrive
bind mount and avoid sharing `.venv`, file modes, and line endings with the
host. A working, policy-approved container runtime is still a host prerequisite.

Do not use privileged mode, mount the host Docker socket or Azure/Kubernetes
credential directories, or bake credentials into the image. Keep package
installation in the image build and run day-to-day commands as the non-root
user. If corporate proxy or certificate configuration is needed, use the
approved trust configuration rather than disabling TLS verification.

A container standardizes local tooling and filesystem permissions, not
Entra sign-in, Conditional Access, or Azure RBAC. For optional live checks,
sign in to `az` and `azd` explicitly inside the container using an approved
flow, then confirm the selected subscription and tenant before running
`doctor --check-azure`. Use only the access needed for the checks; don't
automatically sign in, register providers, or provision on container startup.

## First manual test

Run this from the repository root in the freshly rebuilt container, after
the automatic image build finishes. This is a local acceptance test;
do not sign in to Azure, apply the overlay, or provision resources.

```bash
/opt/azethel-venv/bin/python -m unittest discover -s tests -v
/opt/azethel-venv/bin/python -m pip check
./azethel --help
./azethel az version --output json
./azethel azd version
./azethel az bicep build --file infra/main.bicep --stdout >/dev/null
kubectl kustomize k8s/overlays/azure-demo >/dev/null
```

Pass criteria: every command exits zero, Azure CLI version output is valid
JSON, Bicep compiles, and Kustomize renders the overlay. If any command fails,
save the exact failure and resolve it before moving to live checks. Successful
rendering is not permission to apply the overlay or evidence that deployment
will work.

The [deployment plan's acceptance gate](.azure/deployment-plan.md#developer-environment)
also includes kubectl/kubelogin version checks and is the authoritative gate
for the first Codespaces session.

### Container acceptance (2026-12-03)

The Linux x86-64 image built successfully with the locked Python dependencies
and editable CLI installed. All 51 tests passed with the real checkout mounted
read-only, networking disabled, and no Azure sign-in. CLI help, Azure CLI/azd
passthrough, Bicep compilation, Kustomize rendering, and tool versions passed.
The `./azethel` launcher also passed from a login shell whose PATH omits the
virtual environment. ARM64 and a hosted Codespaces session have not been run.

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
