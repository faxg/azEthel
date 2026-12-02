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

1. Make developer tooling reproducible with the proposed Dev Container below.
   Validate from a clean rebuild without signing in to Azure. Kustomize
   rendering is still outstanding; Bicep compiled in an earlier local check.
2. Resolve the [open ETHEL inputs](.azure/ethel-alignment.md): model and
   derivation configuration, separate migration/runtime database roles and
   secure bootstrap, hostname/TLS, and measured per-process resource sizing.
3. Keep the two PostgreSQL provisioning phases and the [deployment
   gates](.azure/deployment-plan.md) intact. Only proceed to live validation
   when the target context and required access have been independently
   confirmed. Don't add workload manifests based on guessed inputs.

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

First acceptance gate, from the container checkout with the CLI installed:

```bash
.venv/bin/python -m unittest discover -s tests -v
./azethel --help
./azethel az version --output json
./azethel azd version
./azethel az bicep build --file infra/main.bicep --stdout >/dev/null
kubectl kustomize k8s/overlays/azure-demo >/dev/null
```

These are local checks; successful rendering isn't permission to apply the
overlay or evidence that the deployment will work.
