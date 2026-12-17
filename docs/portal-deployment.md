# Deploy from the Azure Portal

## Plan and implementation

1. Publish a generated ARM JSON entry point for the README button. Azure Portal
   cannot deploy a remote Bicep file directly. Its built-in parameter form asks
   for settings; no separate UI or duplicated foundation is needed.
2. Register providers and the AKS managed-domain preview with explicit consent.
   Call the existing [foundation](../infra/main.bicep), including PostgreSQL.
3. Give a managed identity resource-group Contributor, AKS administration and
   vault-scoped Secrets Officer access. Prepare database extensions and managed
   HTTPS, import actual foundation outputs into private temporary azd state,
   then run the existing `azethel deploy --check` and `azethel deploy --yes`.
   Builds, source/license pins, migrations, credential creation, release locks,
   dependency checks and HTTPS rollout remain in the existing CLI.
4. Publish login links only after a successful release and trusted HTTP 200 on
   `/readyz`. Validate templates and orchestration offline; separately approve
   a billable deployment and browser acceptance before claiming live success.

## Before deploying

- Use a **new, dedicated resource group**. Do not mix environments or unrelated
  resources in it. The form's resource-group location is distinct from the
  application region, AI region and temporary runner region.
- Use a subscription **Owner**, or equivalent permissions to create resources,
  role definitions and role assignments at subscription scope. Contributor
  alone is insufficient. Sign in as the Microsoft Entra user who should
  administer the deployment. Azure Resource Manager uses that user's object ID
  for the administrator grants; there is no object ID field to fill in.
- Review service availability, regional AKS/VM/PostgreSQL and model quotas,
  organizational policy, and the [pinned-source licensing](workload-runbook.md#prerequisites).
  There is no automatic quota increase, SKU substitution, alternate model,
  customer-domain fallback or insecure HTTP fallback.

## Fill in the form

1. **Target:** Select your subscription and dedicated resource group. Choose
   an **Environment Name** (`ethel` by default).
2. **Regions:** Pick an **Application Region** for the application and its data
   and an independent **AI Region** for Foundry and the models. Both default to
   Sweden Central. The [region policy](../config/eu-data-boundary-regions.txt)
   limits the lists but does not guarantee availability or quota.
3. **Credential:** Enter a strong **Postgres Admin Password** and retain it
   for retries. Azure enforces PostgreSQL password complexity. This password
   is separate from the generated App password and is never an output.
4. **Recovery only:** Leave **Rollout Id** at `initial` for a new deployment.
   Change it only as described in [recovery](#identity-persistence-and-recovery).
5. **Review and consent:** Review the pinned GitLab tags in the **Deployment
   Consent** help text. Select `I agree` only if you accept the costs,
   public HTTPS exposure, provider registrations and the subscription-wide
   AKS `DefaultDomainPreview` registration. Preview terms apply; this is a
   dev/test deployment. Resource-group deletion does not undo registration.

The Portal uses [shared AKS, PostgreSQL, model and sizing defaults](../config/settings.json).
The temporary runner uses the default application region (Sweden Central)
regardless of your region choices. Use the [CLI](../README.md#deploy-with-the-cli)
if you need different platform settings.

EthelApp and EthelFlow are built from the reviewed [GitLab repositories, tags
and commits](../config/sources.json), not form inputs. The exact source list
for this Portal release is in `metadata.workloadSources` in the
[generated template](../infra/portal/azuredeploy.json). The shared CLI verifies
that each tag resolves to its pinned commit before building images.

## Deploy and sign in

1. Use the README button, fill in the form, and confirm **Review + create / Create**.
   Infrastructure, preview registration and image builds can take a long time.
   No local checkout, Docker daemon, GitHub token or service-principal password
   is needed; the repository and pinned upstream sources must be public.
2. Watch Azure deployment operations and the two `azethel-portal-*`
   deployment-script resources. Success means the workload release and trusted
   HTTPS readiness passed, not merely that the foundation exists.
3. Open the deployment's **Outputs**:

   | Output | Use |
   |---|---|
   | `APP_URL` | Open EthelApp over public HTTPS |
   | `ADMIN_USERNAME` | Sign in as `ethelapp_admin` |
   | `ADMIN_PASSWORD_URL` | Open Key Vault's Secrets blade; select `ethelapp-admin-password`, its current version, then **Show Secret Value** |
   | `KEY_VAULT_NAME` | Locate credentials if a Portal navigation link changes |
   | `REGISTRATION_ROLE_*_ID` | Subscription-scoped registration role/assignment cleanup |

   The Entra user who started the deployment gets vault secret-read access;
   other users need their own authorization. Never paste passwords into issues
   or deployment logs. PostgreSQL and model API credentials are stored in the
   same vault; no secret values are deployment outputs.
4. Complete the [browser acceptance checklist](workload-runbook.md#acceptance).
   `/readyz` and offline tests do not establish login, chat, document retrieval,
   attachments, OCR, throughput or repeat-rollout acceptance.

## Identity, persistence and recovery

The bootstrap identity has no Owner or role-assignment-write permission.
Its Contributor scope is the dedicated group; secret permissions are limited
to the created vault and Kubernetes administration to the created cluster.
A small subscription custom role additionally permits subscription/provider
reads and provider/feature **registration** (`*/register/action`), but not
deployments outside the group. These grants remain for deliberate retries.

The application still uses the existing runtime/bootstrap Workload Identities,
private PostgreSQL and private Foundry endpoint. Only App is publicly routed.
Deployment scripts use temporary ACI/storage resources, removed on success.
After failure, those supporting resources and logs are retained for one day,
then expire; charges can accrue until cleanup. Temporary azd state is not a
durable operator checkout; Azure deployment outputs, Key Vault and the release
ConfigMap are the durable records.

On failure, stop and inspect the failing operation. Resources, ACR builds,
database changes and preview registration are **not rolled back**. Follow the
[release-lock recovery procedure](workload-runbook.md#recovery); never blindly
remove locks or rerun infrastructure to repair an application failure.
Retry as the **same** Entra user, with the same group, environment, settings
and PostgreSQL password.
Changing `rolloutId` deliberately reruns the deployment scripts; leave it
unchanged to avoid repeating an already successful rollout. Reusing the same
App vault secret does not rotate the App password or erase data.

For ongoing CLI operations, create a local azd environment with the original
name and subscription, save `AZURE_RESOURCE_GROUP` and `AZURE_TENANT_ID`, and
import the non-secret `properties.outputs` of the `portal-foundation` group
deployment with `azd env set <output-name> <value> --environment <name>`.
Save `POSTGRES_ADMIN_PASSWORD` as
`akvs://<subscription>/<vault>/postgres-admin-password` and
`ETHELAPP_ADMIN_PASSWORD` as
`akvs://<subscription>/<vault>/ethelapp-admin-password`, never plaintext.
Before using `provision`, also restore the original selected regions, the
platform defaults used by that Portal deployment, and `PROVISION_POSTGRES=true`.
Current CLI defaults may have changed. Run `deploy --check` before a separate,
confirmed workload change.

Deleting the **entire resource group** is destructive and removes the app and
its data. It does not undo subscription feature/provider registrations or
delete the subscription custom role and assignment. After all deployment work
has stopped, retain their output IDs and remove those two grants separately
with an authorized identity:

```bash
az role assignment delete --ids <REGISTRATION_ROLE_ASSIGNMENT_ID>
az role definition delete --name <REGISTRATION_ROLE_DEFINITION_ID>
```

Do not unregister shared subscription features/providers as routine cleanup.
Soft-deleted Key Vaults and external backups have their own retention behavior.

## Publishing and maintaining the button

The entry point is [main.bicep](../infra/portal/main.bicep); it wraps the
existing foundation modules. [build-portal.sh](../scripts/build-portal.sh)
compiles and inlines those modules and both runner scripts into
[azuredeploy.json](../infra/portal/azuredeploy.json), then adds the shared
region defaults and allowlist, the immutable azEthel source revision, and the
GitLab pins from that revision for review. Use the generated JSON
entry point, not the wrapper Bicep directly. Do not hand-edit generated
JSON or replace the pinned revision with a branch/tag. Commit runtime changes
first, then regenerate so the fetched CLI source includes those changes.

```bash
bash scripts/build-portal.sh
bash scripts/build-portal.sh --check
bash tests/run.sh tests/portal.bats tests/deploy.bats
```

`--check` verifies generated content using the artifact's recorded revision;
unrelated later commits do not move the runtime pin. CI checks this too.
Publish the generated JSON on the public repository's `main` branch before
expecting the README button to work. A fork must change both the README raw
template URL and the runner's source repository URL, then regenerate.

The runner uses a supported deployment-script Azure CLI image, pinned
`aks-preview`/kubelogin, and the azd/kubectl pins from the Dev Container.
Its image must provide `tdnf`; required packages are installed only inside
the temporary Azure runner, not on the operator's machine. Changes to tool
pins, source contracts, templates or scripts require regeneration and focused
checks. Before advertising a validated deployment, perform a separately
approved fresh-subscription Portal deployment, administrator browser login,
repeat rollout and destructive teardown/cleanup check.
