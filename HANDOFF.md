# azEthel development handoff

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

## Resume here

1. Implement the proposed Dev Container below, with pinned tools and a
   container-local `.venv`.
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

## Recommended Dev Container (not implemented)

Use one non-root Linux VS Code Dev Container with a pinned Python base image
and pinned versions of Git, Azure CLI (meeting the existing minimum), Azure
Developer CLI, Bicep, kubectl, and kubelogin. Use `kubectl kustomize` rather
than installing a second renderer. Install the CLI from `requirements.lock`
into a container-local `.venv` so the existing `./azethel` launcher works and
never picks up a Windows virtual environment. On Windows, prefer **Clone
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
installing the CLI from `requirements.lock`. This is a local acceptance test;
do not sign in to Azure, apply the overlay, or provision resources.

```bash
.venv/bin/python -m unittest discover -s tests -v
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
script directly. Dev Container setup and the clean Linux acceptance gate
remain outstanding; do not deploy or apply the overlay.
