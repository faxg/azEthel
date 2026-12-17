# Portal deployment

The [Deploy to Azure button](../README.md#quick-deploy-azure-portal) creates
the infrastructure, prepares PostgreSQL extensions and managed HTTPS, and runs
the CLI workload release. It requires no local checkout or CLI.

## Before deploying

- Use a **new, dedicated resource group** without unrelated resources.
- Sign in as the Entra user who will administer the deployment. Subscription
  **Owner**, or equivalent resource, role-definition, and role-assignment
  permissions, is required; Contributor alone is insufficient. Administrator
  grants use the signed-in user's object ID.
- Review regional service availability, AKS/VM/PostgreSQL and model quotas,
  organizational policy, and [source licensing](workload-runbook.md#prerequisites).
  There is no automatic quota increase, SKU/model substitution, custom-domain
  fallback, or HTTP fallback.
- The repository and pinned upstream sources must be public. No Docker daemon,
  GitHub token, or service-principal password is needed.

## Fill in the form

| Field | Value |
|---|---|
| Target | Subscription, dedicated resource group, and **Environment Name** (`ethel` by default) |
| Application Region | Region for the application and its data; defaults to Sweden Central |
| AI Region | Independent Foundry/model region; defaults to Sweden Central |
| Postgres Admin Password | Strong password, retained for retries; separate from the generated App password |
| Rollout Id | Leave at `initial` except for a deliberate [retry or repeat release](#identity-persistence-and-recovery) |
| Deployment Consent | Review the pinned GitLab tags; select `I agree` to accept costs, public HTTPS, provider registration, the subscription-wide AKS `DefaultDomainPreview`, and project-scoped Foundry User access for the administrator |

This is a dev/test deployment subject to preview terms. Deleting its group
does not undo subscription registrations. The [region allowlist](../config/eu-data-boundary-regions.txt)
does not guarantee availability or quota.

The form uses [shared platform defaults](../config/settings.json); use the
[CLI](../README.md#cli-walkthrough) for other settings. Resource-group,
application, AI, and runner locations are distinct. The temporary runner uses
Sweden Central regardless of the selected regions.

Builds use reviewed [GitLab tags and commits](../config/sources.json), not form
inputs. `metadata.workloadSources` in the [generated template](../infra/portal/azuredeploy.json)
records its exact pins; the CLI verifies each tag's commit before building.

## Deploy and sign in

1. Open the button, fill in the form, and confirm **Review + create / Create**.
2. Monitor Azure deployment operations and the `azethel-portal-prerequisites`
   and `azethel-portal-rollout` deployment scripts.
3. After successful workload release and trusted HTTPS readiness, open **Outputs**:

   | Output | Use |
   |---|---|
   | `APP_URL` | Open EthelApp |
   | `ADMIN_USERNAME` | Sign in as `ethelapp_admin` |
   | `ADMIN_PASSWORD_URL` | Open Key Vault; select `ethelapp-admin-password`, its current version, then **Show Secret Value** |
   | `KEY_VAULT_NAME` | Locate the credential vault |
   | `REGISTRATION_ROLE_*_ID` | Retain for subscription-grant cleanup |

4. Complete [browser acceptance](workload-runbook.md#acceptance).

The deploying Entra user receives vault secret-read access; other users need
separate authorization. No passwords or model keys are deployment outputs.
Never paste them into issues or logs.

## Identity, persistence and recovery

The runner identity has group-scoped Contributor, vault-scoped Secrets Officer,
and cluster administration. A subscription custom role permits provider/feature
registration and reads, not deployments outside the group. It has no Owner or
role-assignment-write permission. Grants remain for retries.

Temporary ACI/storage resources are removed on success; after failure, they
and their logs are retained for one day. Charges can accrue until cleanup.
Deployment outputs, Key Vault, and the release ConfigMap are durable records;
the runner's temporary azd state is not.

Failures **do not roll back** resources, builds, database changes, or registrations.
Inspect the failing operation and follow [release-lock recovery](workload-runbook.md#recovery).
Retry as the **same Entra user**, with the same group, environment, settings,
and PostgreSQL password. Change `rolloutId` only to deliberately rerun scripts.
Reusing the App vault secret preserves its password and application data.

### Continue with the CLI

1. Create a local azd environment with the original name and subscription.
2. Save `AZURE_RESOURCE_GROUP` and `AZURE_TENANT_ID`. Import the non-secret
   `properties.outputs` from the `portal-foundation` group deployment using
   `azd env set <output-name> <value> --environment <name>`.
3. Save `POSTGRES_ADMIN_PASSWORD` as
   `akvs://<subscription>/<vault>/postgres-admin-password` and
   `ETHELAPP_ADMIN_PASSWORD` as
   `akvs://<subscription>/<vault>/ethelapp-admin-password`, never plaintext.
4. Before `provision`, restore the deployment's regions and platform settings
   and set `PROVISION_POSTGRES=true`; current CLI defaults may differ.
5. Run `./azethel validate --deployed` and `./azethel deploy --check` before any
   separately confirmed change.

## Cleanup

Deleting the **entire resource group** removes the application and its data.
Subscription registrations and the custom registration role/assignment remain.
After deployment work stops, use their output IDs to remove the two grants
with an authorized identity:

```bash
az role assignment delete --ids '<REGISTRATION_ROLE_ASSIGNMENT_ID>'
az role definition delete --name '<REGISTRATION_ROLE_DEFINITION_ID>'
```

Do not unregister shared subscription features/providers as routine cleanup.
Soft-deleted Key Vaults and external backups have their own retention behavior.

## Publishing and maintaining the button

[main.bicep](../infra/portal/main.bicep) wraps the foundation.
[build-portal.sh](../scripts/build-portal.sh) generates
[azuredeploy.json](../infra/portal/azuredeploy.json) with inlined modules and
runner scripts, shared region settings, an immutable azEthel revision, and
that revision's GitLab pins. The Portal deploys this JSON, not remote Bicep.
Do not hand-edit it or replace the revision with a branch/tag.

Commit runtime changes before regenerating so the source pin includes them:

```bash
bash scripts/build-portal.sh
bash scripts/build-portal.sh --check
bash tests/run.sh tests/portal.bats tests/deploy.bats
```

`--check` and CI verify generated content against its recorded revision.
Regenerate after changing tool pins, sources, templates, or runner scripts.
The runner requires an Azure CLI image with `tdnf`, pinned `aks-preview` and
kubelogin, and the Dev Container's azd/kubectl versions.

Publish the JSON on public `main` for the README button. Forks must update both
the button's template URL and the runner's source repository URL, then regenerate.
Live validation requires separately approved provisioning, administrator login,
repeat rollout, and destructive teardown; offline checks do not cover these.
