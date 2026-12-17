# Workload deployment runbook

`azethel deploy` installs pinned EthelApp and all 13 EthelFlow processes in
the `ethel` namespace on an existing foundation. Only App is exposed publicly.

Use the [CLI walkthrough](../README.md#cli-walkthrough) to provision infrastructure,
or [Portal deployment](portal-deployment.md) for a combined setup and release.
`provision` does not deploy workloads; `deploy` does not repair infrastructure.
Neither operation rolls back partial changes after failure or cancellation.

## Prerequisites

Select the intended azd environment. `deploy --check` verifies saved targets,
source refs, Azure resource state, secret metadata, and AKS capabilities using
a private temporary Entra kubeconfig. It does not write Azure/Kubernetes
state, call models, or verify image builds/pulls and pod dependency access.

Check or enable these prerequisites separately from rollout, using the
selected environment's targets:

| Prerequisite | Setup and readback |
|---|---|
| Private PostgreSQL | Read `az postgres flexible-server parameter show --name azure.extensions` for the targeted server. After approval, set `azure.extensions` to the **merged** list including `uuid-ossp` and `vector`; read it back and check pending restart. Preserve other extensions. |
| Managed Gateway API | Check the Gateway and HTTPRoute CRDs and an Accepted `approuting-istio` GatewayClass. For missing capabilities, see [AKS application routing](https://learn.microsoft.com/azure/aks/app-routing-gateway-api) and `az aks update --enable-gateway-api --enable-app-routing-istio`. |
| Managed `aksapp.io` DNS and TLS | Obtain explicit preview consent. Follow the [existing-cluster procedure](https://learn.microsoft.com/azure/aks/app-routing-default-domain#enable-on-an-existing-cluster), verify CLI/extension support, and use `--nginx None` when enabling the add-on. Verify `az aks approuting defaultdomain show` and an Established `DefaultDomainCertificate` CRD. Stop if unavailable; the CLI has no customer-domain or HTTP fallback. |
| Foundry | Require both deployments, private networking, and enabled Key Vault key metadata. See [Foundry integration](foundry-integration.md). |
| Image licensing | Before public access or image distribution, verify the licenses of the exact [source pins](../config/sources.json). The reviewed pins use AGPLv3; retain notices and make corresponding source available as required, including the applied Flow patch. |

For managed domains, use Azure CLI 2.86.0+ and `aks-preview` 19.0.0b26+.
If the check fails, run the printed read-only `az aks approuting defaultdomain
show` command and inspect permissions, connectivity, and CLI support before
assuming the domain is disabled. Preview registration and enablement require
separate consent; they are not part of `deploy --check`.

The first rollout generates the App password. See
[administrator setup](../README.md#initial-ethelapp-administrator) for overrides
and resets. Review [node sizing](../config/settings.json), quota, and costs;
passing preflight does not establish workload capacity.

## Rollout

Run the read-only check first:

```bash
./azethel deploy --check
```

After it passes, review the target, costs, and public exposure, then confirm
the billable release:

```bash
./azethel deploy
```

1. Acquire the namespace release lock and prepare the App administrator
   credential. ACR Tasks build clean Git exports from the reviewed pins, not
   the worktree or `--check` source overrides. Releases use verified digests. The
   [Flow patch](../scripts/patches/ethelflow-azure-extensions.patch) makes the
   pinned migration verify bootstrap-installed extensions rather than run admin DDL.
2. Apply node settings and private bindings. Setup Jobs prepare database roles,
   run migrations, and configure the App-to-Flow key and App login.
3. Check PostgreSQL TLS, Blob create/read/delete through Workload Identity,
   and private Foundry embeddings and Responses. Roll out agents, the worker,
   Flow main, then App.
4. Publish managed HTTPS. Require a Programmed Gateway, Accepted/ResolvedRefs
   route, and trusted HTTP 200 on `/readyz`. Record URL and image metadata in
   `azethel-release`, then release the lock.

### Updating the release

Repeat deployments rebuild reviewed pins, rerun setup and migrations, and
preserve credentials and data. There is no zero-downtime or automatic rollback guarantee.

Before changing upstream versions, review:

- The ref, commit, required files, and markers in [sources.json](../config/sources.json).
- Migration compatibility, licenses, and data-recovery plans.
- The [Flow patch](../scripts/patches/ethelflow-azure-extensions.patch) and
  [build logic](../scripts/deploy-images.sh); the patch applies only to its pinned commit.

`deploy --check --app-ref <ref>` and `--flow-ref <ref>` inspect alternate source
contracts; they do **not** select rollout sources or prove build compatibility.
Update the reviewed pins before a separately approved release, then repeat
[acceptance](#acceptance), including preserved data and credentials.
For model or key changes, use the [Foundry procedure](foundry-integration.md#rotation-and-model-changes).

## Recovery

1. Verify the environment, cluster, and failing stage. Inspect logs without
   sharing secrets or native tokens. Do not rerun `provision`, rotate
   credentials, or delete the namespace to bypass a workload failure.
2. Check Jobs, Job-owned pods, and ACR Tasks. Wait until all writes stop.
   An interrupted client does not stop these operations.
3. Inspect `azethel-release-lock` in `ethel`: confirm its owner, UID, and
   resource version. Reconcile database and Key Vault state.
4. Remove **only a verified stale lock**, with UID and resource-version
   preconditions. If its status is uncertain, leave it in place.
5. Fix the cause, rerun preflight, and confirm the original operation on the
   **same target**.

Password reset stages the new credential in Key Vault before running the App
reset Job, then updates the durable secret after success. If PostgreSQL changed
but the durable secret did not, recover the new value from the staged secret
and reconcile both before clearing the lock. Cleanup failure can also retain
the lock after a successful reset.

For infrastructure failures, inspect Azure deployment operations and Activity
Log. Correct AKS API-server delegation in Bicep and reconcile; do not delete
the subnet as a workaround.

## Acceptance

In a normal browser, verify trusted HTTPS without an Azure login, tunnel, or
private DNS. Require App authentication, sign in as `ethelapp_admin`, and use
the `ethz` workspace:

- Send ordinary chat; refresh and verify persisted results.
- Upload and index [known demo documents](../README.md#try-document-retrieval);
  verify answers referring to one and multiple documents.
- Exercise PDF and image attachments and a scanned-PDF OCR case. Verify
  requests through App/Flow, not just the provider APIs.
- Test a slow chat over public HTTPS. Record the timeout and whether the turn
  persisted; do not automatically retry uncertain requests.
- Sign out and verify protected actions require login.

After an approved repeat rollout, verify the same URL, healthy workloads,
preserved data, and unchanged credentials. Record versions and observed limits.
Local tests and `/readyz` do not cover browser acceptance or capacity;
teardown/recreation requires separate destructive-test approval.
